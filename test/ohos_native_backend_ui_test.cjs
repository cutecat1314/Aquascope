// Active ArkTS/N-API boundary.
const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick } = require('./support/native_runtime.cjs');

function setup() {
  const f = fixture();
  const calls = [];
  const native = {
    initialize(root) { calls.push(['initialize', root]); return JSON.stringify({ ok: true }); },
    dispatch(method, payload) { calls.push([method, payload]); return JSON.stringify({ ok: true, output: '', error: '' }); },
    async dispatchAsync(method, payload) { return native.dispatch(method, payload); },
    shutdown() { calls.push(['shutdown']); },
  };
  f.stubs['libaquascope_core.so'] = { default: native };
  f.stubs['@ohos.security.certManager'] = { default: {
    CertType: { CA_CERT_SYSTEM: 0 }, getCertificateStorePath: () => '/system/test-ca'
  } };
  const { NativeUiStore: ui } = f.load('../nativeui/NativeUiStore');
  const { NativeCore: core } = f.load('../backend/native/NativeCore');
  ui.initialize();
  return { ...f, native, calls, ui, core };
}
const snapshot = () => ({ version: 1, ready: true, fallback: false, running: false,
  busy: false, port: 9099, total: 1, confirmClear: true, error: '',
  items: [{ id: '1', method: 'GET', host: 'example.test', path: '/', url: 'http://example.test/',
    status: 200, reason: 'OK', time: '', type: '', bytes: 10, duration: '' }] });

test('certificate export uses platform document service and propagates cancellation', async () => {
  const f = setup(); f.core.initialize('/sandbox');
  const query = JSON.stringify({feature:'certificates',action:'export_ca'});
  await assert.rejects(f.ui.invoke('editor',query), /certificate_file_service_unavailable/);
  const received=[];
  f.ui.bindPlatform({ certificateFile: async payload => { received.push(payload); return null; } });
  assert.equal(await f.ui.invoke('editor',query),null);
  assert.deepEqual(received,[query]);
  assert.equal(f.calls.filter(c=>c[0]==='editor').length,0);
  f.ui.bindPlatform({ certificateFile: async () => '{"saved":true}' });
  assert.equal(await f.ui.invoke('editor',query),'{"saved":true}');
  await f.ui.invoke('editor',JSON.stringify({feature:'certificates',action:'generate_ca'}));
  assert.equal(f.calls.filter(c=>c[0]==='editor').length,1);
});

test('configuration import and export use file picker ports without changing native API methods', async () => {
  const f=setup();f.core.initialize('/sandbox');
  const payload=JSON.stringify({feature:'map',action:'import',fields:[]});
  await assert.rejects(f.ui.invoke('editor',payload),/configuration_file_service_unavailable/);
  const selected=[];
  f.ui.bindPlatform({configurationFile:async query=>{selected.push(query);return null;}});
  assert.equal(await f.ui.invoke('editor',payload),null);assert.deepEqual(selected,[payload]);
  assert.equal(f.calls.filter(call=>call[0]==='editor').length,0);
  f.ui.bindPlatform({configurationFile:async()=>'{"saved":true}'});
  assert.equal(await f.ui.invoke('editor',JSON.stringify({feature:'network',action:'export'})),'{"saved":true}');
  await f.ui.invoke('editor',JSON.stringify({feature:'map',action:'save',fields:[]}));
  assert.equal(f.calls.filter(call=>call[0]==='editor').length,1);
});

test('history file operations delegate to native document services and preserve cancellation', async () => {
  const f=setup();f.core.initialize('/sandbox');const payload=JSON.stringify({feature:'history',action:'history_import'});
  await assert.rejects(f.ui.invoke('editor',payload),/history_file_service_unavailable/);
  const seen=[];f.ui.bindPlatform({historyFile:async value=>{seen.push(value);return null;}});
  assert.equal(await f.ui.invoke('editor',payload),null);assert.deepEqual(seen,[payload]);
  f.ui.bindPlatform({historyFile:async()=>'{"archive":true}'});
  assert.equal(await f.ui.invoke('editor',JSON.stringify({feature:'history',action:'history_export'})),'{"archive":true}');
  await f.ui.invoke('editor',JSON.stringify({feature:'history',action:'history_list'}));
  assert.equal(f.calls.filter(call=>call[0]==='editor').length,1);
});

test('native initialization fails closed and shutdown disables dispatch', async () => {
  const f = setup();
  await assert.rejects(f.ui.invoke('getSnapshot'), /native_not_ready/);
  assert.equal(f.core.initialize(''), false);
  assert.equal(f.core.initialize('/sandbox'), true);
  assert.equal(f.core.initialize('/sandbox'), true);
  assert.equal(f.calls.filter(call => call[0] === 'initialize').length, 1);
  f.ui.stop();
  assert.equal(f.core.available(), false);
  assert.equal(f.core.invoke('getSnapshot', '').error, 'native_not_initialized');
  assert.equal(f.calls.filter(call => call[0] === 'shutdown').length, 1);
});
test('failed native startup stops polling and retryStart recovers without duplicating state', async () => {
  const f = setup();
  f.core.shutdown();
  let ready = false;
  f.native.initialize = (root) => {
    f.calls.push(['initialize-attempt', root]);
    return JSON.stringify(ready ? { ok: true } : { ok: false, error: 'spool_directory_unavailable' });
  };
  const intervals = [];
  const originalSetInterval = global.setInterval;
  const originalClearInterval = global.clearInterval;
  global.setInterval = (callback, delay) => { intervals.push({ callback, delay, cleared: false }); return intervals.length; };
  global.clearInterval = (id) => { if (intervals[id - 1]) intervals[id - 1].cleared = true; };
  try {
    f.ui.start('/sandbox-retry');
    assert.equal(f.storage.get('nativeUiReady'), false);
    assert.equal(f.storage.get('nativeUiError'), 'spool_directory_unavailable');
    assert.equal(intervals.length, 0, 'failed initialization must not poll');
    ready = true;
    f.ui.retryStart();
    assert.equal(f.core.available(), true);
    assert.equal(intervals.length, 1, 'successful retry starts exactly one polling timer');
    assert.equal(intervals[0].cleared, false);
    f.ui.retryStart();
    assert.equal(intervals[0].cleared, true, 'restart clears the previous timer');
    assert.equal(intervals.length, 2);
    f.ui.stop();
  } finally {
    global.setInterval = originalSetInterval;
    global.clearInterval = originalClearInterval;
  }
});

test('background polling slows without dropping MCP commands and foreground restores 500ms', async () => {
  const f = setup();
  const intervals = [];
  const receipts = [];
  const commandHandled = deferredReceipt();
  let stops = 0;
  f.ui.bindPlatform({
    running: () => false,
    startCapture: async () => true,
    stopCapture: async () => { stops++; return true; },
  });
  const originalDispatch = f.native.dispatch;
  f.native.dispatch = (method, payload) => {
    if (method === 'platformState') {
      const receipt = JSON.parse(payload);
      receipts.push(receipt);
      if (receipt.id === 7) commandHandled.resolve();
    }
    return originalDispatch(method, payload);
  };
  const originalSetInterval = global.setInterval;
  const originalClearInterval = global.clearInterval;
  global.setInterval = (callback, delay) => {
    const id = intervals.length + 1;
    intervals.push({ id, callback, delay, cleared: false });
    return id;
  };
  global.clearInterval = (id) => {
    const interval = intervals.find(item => item.id === id);
    if (interval) interval.cleared = true;
  };
  try {
    f.ui.start('/sandbox-foreground');
    assert.equal(intervals.length, 1);
    assert.equal(intervals[0].delay, 500);
    const first = intervals[0];
    f.ui.onBackground();
    assert.equal(first.cleared, true);
    assert.equal(intervals.length, 2);
    assert.equal(intervals[1].delay, 2000);
    f.ui.onBackground();
    assert.equal(intervals.length, 2, 'duplicate background events do not create timers');

    f.native.dispatch = (method, payload) => {
      if (method === 'getSnapshot') {
        const state = { ...snapshot(), platformCommand: { id: 7, enabled: false } };
        return JSON.stringify({ ok: true, output: JSON.stringify(state), error: '' });
      }
      if (method === 'platformState') {
        const receipt = JSON.parse(payload);
        receipts.push(receipt);
        if (receipt.id === 7) commandHandled.resolve();
      }
      return originalDispatch(method, payload);
    };
    intervals[1].callback();
    await commandHandled.promise;
    assert.equal(stops, 1, 'background MCP capture command still reaches platform');
    assert.equal(receipts.some(item => item.id === 7 && item.error === ''), true,
      JSON.stringify(receipts));

    f.ui.onForeground();
    assert.equal(intervals.length, 3);
    assert.equal(intervals[2].delay, 500);
    assert.equal(intervals[1].cleared, true);
    f.ui.onForeground();
    assert.equal(intervals.length, 3, 'duplicate foreground events do not duplicate polling');
    f.ui.stop();
    assert.equal(intervals[2].cleared, true);
  } finally {
    f.ui.onForeground();
    f.ui.stop();
    global.setInterval = originalSetInterval;
    global.clearInterval = originalClearInterval;
  }
});

test('pushed platform command is deduplicated against the snapshot poll', async () => {
  const f = setup();
  const receipts = [];
  let listener = null;
  f.native.setCommandListener = (callback) => {
    if (callback === null) listener = null;
    else listener = callback;
    return JSON.stringify({ ok: true, output: 'true', error: '' });
  };
  f.ui.bindPlatform({
    async stopCapture() { return true; },
    async startCapture() { return true; },
    running() { return false; },
  });
  f.ui.start('/sandbox-push');
  const originalDispatch = f.native.dispatch;
  f.native.dispatch = (method, payload) => {
    if (method === 'platformState') receipts.push(JSON.parse(payload));
    return originalDispatch(method, payload);
  };
  assert.equal(typeof listener, 'function');
  listener({ id: 41, enabled: false });
  listener({ id: 41, enabled: false });
  f.ui.handlePlatformCommand(41, false);
  await tick();
  assert.equal(receipts.filter(item => item.id === 41 && item.error === '').length, 1,
    'push and poll must execute the same command once');
  f.ui.handlePlatformCommand(40, true);
  assert.equal(receipts.some(item => item.id === 40), false, 'stale ids are ignored');
  f.ui.stop();
});

function deferredReceipt() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

test('capture receipts carry the command terminal state instead of a lagging platform read', async () => {
  const f = setup();
  const intervals = [];
  const receipts = [];
  let handled = deferredReceipt();
  let commandId = 11;
  let commandEnabled = false;
  // The system VPN state file is refreshed after start/stopCapture resolves,
  // so a read taken at receipt time still returns the previous value. This is
  // the window that made every stop answer "vpn_state_mismatch" on device
  // (review.md, R7); the receipt must report the command's own terminal state.
  let platformRunning = true;
  f.ui.bindPlatform({
    running: () => platformRunning,
    startCapture: async () => true,
    stopCapture: async () => true,
  });
  const originalDispatch = f.native.dispatch;
  const originalSetInterval = global.setInterval;
  const originalClearInterval = global.clearInterval;
  global.setInterval = (callback, delay) => {
    intervals.push({ id: intervals.length + 1, callback, delay, cleared: false });
    return intervals.length;
  };
  global.clearInterval = (id) => {
    const interval = intervals.find(item => item.id === id);
    if (interval) interval.cleared = true;
  };
  try {
    f.native.dispatch = (method, payload) => {
      if (method === 'platformState') {
        const receipt = JSON.parse(payload);
        receipts.push(receipt);
        // The UI action path also reports id 0 before the command receipt
        // arrives, so wait for the receipt that closes the pending command.
        if (receipt.id === commandId) handled.resolve();
        return JSON.stringify({ ok: true, output: 'true', error: '' });
      }
      if (method === 'getSnapshot') {
        return JSON.stringify({
          ok: true, error: '',
          output: JSON.stringify({
            ...snapshot(), platformCommand: { id: commandId, enabled: commandEnabled },
          }),
        });
      }
      if (method === 'getConfig') {
        return JSON.stringify({
          ok: true, error: '',
          output: JSON.stringify({ vpn: {
            proxyHost: '127.0.0.1', proxyPort: 9123,
            allowApps: [], disallowApps: [], proxyPassDomains: [],
          } }),
        });
      }
      return originalDispatch(method, payload);
    };
    f.ui.start('/sandbox-terminal-state');
    intervals[0].callback();
    await handled.promise;
    await tick();
    const stopReceipt = receipts.find(item => item.id === 11);
    assert.equal(stopReceipt.running, false,
      'a stop receipt must not repeat the pre-command running=true: ' + JSON.stringify(receipts));
    assert.equal(stopReceipt.error, '');

    handled = deferredReceipt();
    commandId = 12;
    commandEnabled = true;
    platformRunning = false; // lagging read again: the tunnel is not listed yet
    intervals[0].callback();
    await handled.promise;
    await tick();
    const startReceipt = receipts.find(item => item.id === 12);
    assert.equal(startReceipt.running, true,
      'a start receipt must report the requested terminal state: ' + JSON.stringify(receipts));
    assert.equal(startReceipt.error, '');
  } finally {
    global.setInterval = originalSetInterval;
    global.clearInterval = originalClearInterval;
    f.ui.stop();
  }
});

test('native commands preserve the typed payload contract', async () => {
  const f = setup(); f.core.initialize('/sandbox');
  for (const value of [true, false]) await f.ui.invoke('setCapture', value);
  await f.ui.invoke('getDetail', { id: 'stable-id' });
  assert.deepEqual(f.calls.slice(1), [['setCapture', 'true'], ['setCapture', 'false'],
    ['getDetail', '{"id":"stable-id"}']]);
});
test('native dispatch failures remain visible and release the capture busy guard', async () => {
  const f = setup(); f.core.initialize('/sandbox');
  f.native.dispatch = () => JSON.stringify({ ok: false, output: '', error: 'port_in_use' });
  f.ui.perform('setCapture', true);
  assert.equal(f.storage.get('nativeUiBusy'), true);
  await tick();
  assert.equal(f.storage.get('nativeUiError'), 'port_in_use');
  assert.equal(f.storage.get('nativeUiBusy'), false);
  assert.equal(f.storage.get('nativeUiRunning'), false);
});
test('native snapshots update existing rows and reject malformed data atomically', () => {
  const f = setup();
  f.ui.apply(JSON.stringify(snapshot()));
  const original = f.storage.get('nativeUiItems')[0];
  const updated = snapshot(); updated.items[0].bytes = 20;
  f.ui.apply(JSON.stringify(updated));
  assert.equal(f.storage.get('nativeUiItems')[0], original);
  assert.equal(original.bytes, 20);
  const invalid = snapshot(); invalid.items.push({ ...invalid.items[0] });
  assert.throws(() => f.ui.apply(JSON.stringify(invalid)));
  assert.equal(original.bytes, 20);
});

test('unchanged snapshots do not republish the observed traffic list', () => {
  const f = setup();
  const initial = snapshot();
  f.ui.apply(JSON.stringify(initial));
  const rows = f.storage.get('nativeUiItems');
  let writes = 0;
  const originalSet = f.storage.set;
  f.storage.set = (key, value) => {
    if (key === 'nativeUiItems') writes++;
    return originalSet(key, value);
  };
  const idle = snapshot();
  idle.total = 2;
  idle.running = true;
  f.ui.apply(JSON.stringify(idle));
  assert.equal(writes, 0, 'totals and capture state alone must not reload rows');
  assert.equal(f.storage.get('nativeUiItems'), rows);
  const reordered = snapshot();
  reordered.items.push({ ...reordered.items[0], id: '2' });
  reordered.total = 2;
  reordered.items.reverse();
  f.ui.apply(JSON.stringify(reordered));
  assert.equal(writes, 1, 'request order must reach the lazy data source');
  assert.deepEqual(f.storage.get('nativeUiItems').map(row => row.id), ['2', '1']);
  f.storage.set = originalSet;
});

test('a polling snapshot is parsed once for UI state and platform commands', () => {
  const f = setup();
  const payload = JSON.stringify(snapshot());
  const intervals = [];
  const originalSetInterval = global.setInterval;
  const originalClearInterval = global.clearInterval;
  const originalParse = JSON.parse;
  let snapshotParses = 0;
  global.setInterval = (callback, delay) => {
    intervals.push({ callback, delay });
    return intervals.length;
  };
  global.clearInterval = () => {};
  global.JSON.parse = function(text, reviver) {
    if (text === payload) snapshotParses++;
    return originalParse.call(this, text, reviver);
  };
  try {
    f.ui.start('/sandbox-single-parse');
    f.native.dispatch = (method) => {
      if (method === 'getSnapshot') {
        return JSON.stringify({ ok: true, output: payload, error: '' });
      }
      return JSON.stringify({ ok: true, output: '', error: '' });
    };
    intervals[0].callback();
    assert.equal(snapshotParses, 1);
    assert.equal(f.storage.get('nativeUiTotal'), 1);
  } finally {
    f.ui.stop();
    global.JSON.parse = originalParse;
    global.setInterval = originalSetInterval;
    global.clearInterval = originalClearInterval;
  }
});

test('A2 retires the legacy MCP background hold and startup reconcile', () => {
  const f = setup();
  const dispatched = [];
  let backgroundCalls = 0;
  f.ui.platform = { onMcpRunningChanged: () => { backgroundCalls++; } };
  f.native.dispatch = (method, payload) => {
    dispatched.push(method);
    return JSON.stringify({ ok: true, output: '', error: '' });
  };
  f.ui.start('/sandbox-mcp-retired');
  f.ui.onForeground();
  f.ui.stop();
  assert.equal(typeof f.ui.syncMcpBackground, 'undefined');
  assert.equal(typeof f.ui.notifyMcpChanged, 'undefined');
  assert.equal(dispatched.includes('editor'), false,
    'startup/foreground must not read the retired native MCP editor');
  assert.equal(backgroundCalls, 0, 'retired MCP must not acquire a background hold');
  f.ui.platform = null;
});

test('traffic snapshots carry the real protocol marker for opaque tunnels', () => {
  const f = setup();
  const state = snapshot();
  state.items[0].protocol = 'TCP tunnel';
  f.ui.apply(JSON.stringify(state));
  assert.equal(f.storage.get('nativeUiItems')[0].protocol, 'TCP tunnel');
  const legacy = snapshot();
  delete legacy.items[0].protocol;
  f.ui.apply(JSON.stringify(legacy));
  assert.equal(f.storage.get('nativeUiItems')[0].protocol, '');
  const invalid = snapshot();
  invalid.items[0].protocol = 42;
  assert.throws(() => f.ui.apply(JSON.stringify(invalid)), /Invalid traffic summary/);
});

test('native detail and advanced editor navigation retain request identity', () => {
  const f = setup(); f.core.initialize('/sandbox');
  f.ui.openDetails('stable-id');
  assert.equal(f.storage.get('nativeUiScreen'), 'detail');
  f.ui.openFeature('http', 'stable-id');
  assert.equal(f.storage.get('nativeUiSeedId'), 'stable-id');
  assert.equal(f.ui.backNative(), true);
  assert.equal(f.storage.get('nativeUiDiscardRequested'), 1);
  f.ui.leaveAdvanced();
  assert.equal(f.storage.get('nativeUiScreen'), 'detail');
  assert.equal(f.storage.get('nativeUiDetailId'), 'stable-id');
});
test('malformed N-API output returns an explicit failure', () => {
  const f = setup(); f.core.initialize('/sandbox');
  f.native.dispatch = () => 'invalid json';
  assert.equal(f.core.invoke('getSnapshot', '').error, 'native_dispatch_failed');
});

test('platform capture failure rolls back native recording and returns actual error', async () => {
  const f = setup(); f.core.initialize('/sandbox');
  const calls = [];
  f.native.dispatch = (method,payload) => {
    f.calls.push([method,payload]);
    return JSON.stringify({ok:true,output:method==='getConfig'?JSON.stringify({vpn:{proxyHost:'127.0.0.1',proxyPort:9123,allowApps:[],disallowApps:[],proxyPassDomains:[]}}):'true',error:''});
  };
  f.ui.bindPlatform({startCapture:async params=>{calls.push(params.proxyPort);throw new Error('permission_denied');},
    stopCapture:async()=>true,running:()=>false,copyText:async()=>true,saveImage:async()=>true,exportFile:async()=>null});
  await assert.rejects(f.ui.invoke('setCapture',true),/permission_denied/);
  assert.deepEqual(calls,[9123]);
  assert.ok(f.calls.some(call=>call[0]==='setCapture'&&call[1]==='false'));
  const receipt=f.calls.find(call=>call[0]==='platformState');
  assert.equal(JSON.parse(receipt[1]).error,'permission_denied');
  f.ui.stop();
});
test('platform clipboard, image and file exports reach SDK ports and preserve cancellation', async () => {
  const f = setup(); f.core.initialize('/sandbox');const calls=[];
  f.ui.bindPlatform({startCapture:async()=>true,stopCapture:async()=>true,running:()=>false,
    copyText:async text=>{calls.push(text);return true;},saveImage:async bytes=>{calls.push([...bytes]);return true;},
    exportFile:async(method,payload)=>{calls.push([method,JSON.parse(payload)]);return null;}});
  assert.equal(await f.ui.invoke('copyText','native-text'),true);
  assert.equal(await f.ui.invoke('saveNativeImage',new Uint8Array([1,2,3])),true);
  assert.equal(await f.ui.invoke('exportBody',{id:'123',side:'response'}),false);
  assert.deepEqual(calls,['native-text',[1,2,3],['exportBody',{id:'123',side:'response'}]]);
  assert.equal(f.calls.filter(call=>['copyText','saveNativeImage','exportBody'].includes(call[0])).length,0);
  f.ui.stop();
});

test('about links reach the platform URL opener without native dispatch', async () => {
  const f=setup();f.core.initialize('/sandbox');const opened=[];
  f.ui.bindPlatform({startCapture:async()=>true,stopCapture:async()=>true,running:()=>false,
    copyText:async()=>true,saveImage:async()=>true,exportFile:async()=>null,
    openUrl:async url=>{opened.push(url);return true;}});
  assert.equal(await f.ui.invoke('openUrl','https://github.com/cutecat1314/Aquascope'),true);
  assert.equal(await f.ui.invoke('openUrl','https://github.com/cutecat1314/Aquascope/issues'),true);
  assert.deepEqual(opened,['https://github.com/cutecat1314/Aquascope','https://github.com/cutecat1314/Aquascope/issues']);
  assert.equal(f.calls.filter(call=>call[0]==='openUrl').length,0);
  f.ui.stop();
});

test('copy URL resolves the string request id and reaches the system clipboard', async () => {
  const f=setup();f.core.initialize('/sandbox');const copied=[];
  f.native.dispatch=(method,payload)=>JSON.stringify({ok:true,output:JSON.stringify({url:'https://native.test/'+JSON.parse(payload).id}),error:''});
  f.ui.bindPlatform({startCapture:async()=>true,stopCapture:async()=>true,running:()=>false,copyText:async text=>{copied.push(text);return true;},saveImage:async()=>true,exportFile:async()=>'/saved/body'});
  assert.equal(await f.ui.invoke('copyUrl','42'),true);
  assert.deepEqual(copied,['https://native.test/42']);
  assert.equal(await f.ui.invoke('exportHar',{}),true);
  f.ui.stop();
});

test('native initialization preserves the backend diagnostic instead of a generic unavailable state', () => {
  const f=setup();f.native.initialize=()=>JSON.stringify({ok:false,error:'invalid_persisted_json:config.cnf'});
  assert.equal(f.core.initialize('/sandbox'),false);
  assert.equal(f.core.invoke('getSnapshot','').error,'invalid_persisted_json:config.cnf');
});

test('actual native DTO output reaches config and editor codecs as serialized JSON', async () => {
  const f=setup();f.core.initialize('/sandbox');
  const config={version:1,port:9099,https:true,theme:'system',locale:'',clearConfirm:true,rules:[]};
  const editor={version:1,feature:'mcp',fields:[],actions:['get'],items:[],output:'',token:'',selected:-1,offset:0,total:0,connected:false};
  f.native.dispatch=(method)=>JSON.stringify({ok:true,output:JSON.stringify(method==='getConfig'?config:editor),error:''});
  const {NativeDetailCodec}=f.load('../nativeui/NativeDetailModels');
  const {NativeAdvancedCodec}=f.load('../nativeui/NativeAdvancedModels');
  assert.equal(NativeDetailCodec.config(await f.ui.invoke('getConfig')).https,true);
  assert.equal(NativeAdvancedCodec.parse(await f.ui.invoke('editor','{}'),'mcp').feature,'mcp');
  f.ui.stop();
});

test('presentation catalog covers the frozen features and resolves every localized title and hint', () => {
  const fs = require('node:fs');
  const path = require('node:path');
  const f = setup();
  const { NativeUiCatalog } = f.load('../nativeui/NativeUiCatalog');
  const { NativeAdvancedCodec } = f.load('../nativeui/NativeAdvancedModels');
  assert.equal(new Set(NativeUiCatalog.features.map(item => item.id)).size, 44);
  assert.deepEqual(NativeUiCatalog.features.map(item => item.id).sort(), [...NativeAdvancedCodec.features].sort());
  for (const locale of ['base', 'en_US', 'zh_CN']) {
    const strings = JSON.parse(fs.readFileSync(path.join(__dirname,
      '../ohos/entry/src/main/resources', locale, 'element/string.json'), 'utf8')).string;
    const values = new Map(strings.map(item => ['app.string.' + item.name, item.value]));
    for (const item of NativeUiCatalog.features) {
      assert.ok(values.get(item.title.id), `${locale} title missing: ${item.id}`);
      assert.ok(values.get(item.hint.id), `${locale} hint missing: ${item.id}`);
      assert.ok(['traffic', 'rules', 'tools', 'settings'].includes(item.group));
    }
    assert.equal(values.size, strings.length, `${locale} has duplicate resource names`);
  }
  assert.equal(NativeUiCatalog.find('domains').group, 'settings');
});

test('A2 hides rule families without a mihomo execution surface while keeping the 44-feature contract', () => {
  const f = setup();
  const { NativeUiCatalog } = f.load('../nativeui/NativeUiCatalog');
  const { NativeFormSchemas } = f.load('../nativeui/NativeFormSchemas');
  assert.equal(NativeUiCatalog.features.length, 44);
  assert.equal(NativeUiCatalog.find('breakpoint').hidden, true);
  assert.equal(NativeUiCatalog.find('crypto').hidden, true);
  assert.equal(NativeUiCatalog.find('mcp').hidden, true);
  assert.equal(NativeUiCatalog.find('paused').hidden, true);
  assert.equal(NativeUiCatalog.find('media').hidden, true);
  assert.equal(NativeUiCatalog.find('replay').hidden, true);
  assert.deepEqual(NativeUiCatalog.visibleFeatures().map(item => item.id).sort(),
    NativeUiCatalog.features.filter(item => !['breakpoint', 'crypto', 'mcp', 'paused', 'media', 'replay'].includes(item.id)).map(item => item.id).sort());
  assert.equal(NativeUiCatalog.visible('breakpoint'), false);
  assert.equal(NativeUiCatalog.visible('crypto'), false);
  assert.equal(NativeUiCatalog.visible('mcp'), false);
  assert.equal(NativeUiCatalog.visible('paused'), false);
  assert.equal(NativeUiCatalog.visible('media'), false);
  assert.equal(NativeUiCatalog.visible('replay'), false);
  assert.equal(NativeUiCatalog.visible('block'), true);
  const choices = (feature, id) => NativeFormSchemas.specs(feature).find(spec => spec.id === id).choices;
  assert.deepEqual(choices('block', 'type'), ['blockRequest']);
  assert.deepEqual(choices('map', 'type'), ['local']);
  assert.deepEqual(choices('rewriteItem', 'type'), ['redirect']);
  assert.deepEqual(choices('surge', 'type'), ['DOMAIN', 'DOMAIN-SUFFIX', 'DOMAIN-KEYWORD',
    'IP-CIDR', 'IP-CIDR6', 'DEST-PORT', 'FINAL']);
});

test('feature discovery accepts Chinese, English, IDs and whitespace', () => {
  const { NativeUiCatalog } = setup().load('../nativeui/NativeUiCatalog');
  const search = query => NativeUiCatalog.features.filter(item => NativeUiCatalog.matches(item, query)).map(item => item.id);
  for (const query of ['断点', '  BREAKPOINT ', 'paused requests']) {
    assert.ok(search(query).some(id => id === 'breakpoint' || id === 'paused'));
  }
  assert.deepEqual(search('clientCertificates'), ['clientCertificates']);
  assert.equal(search('  ').length, 44);
  assert.deepEqual(search('no-such-feature'), []);
});

test('hub system-back restores the native route while editors retain the unsaved-changes handoff', () => {
  const f = setup(); f.core.initialize('/sandbox');
  f.ui.navigate('config');
  f.ui.openFeature('settings');
  f.ui.openFeature('network');
  assert.equal(f.ui.backNative(), true);
  assert.equal(f.storage.get('nativeUiScreen'), 'advanced');
  assert.equal(f.storage.get('nativeUiFeature'), 'network');
  assert.equal(f.storage.get('nativeUiDiscardRequested'), 1);
  // The editor owns its confirmation, then returns to the settings hub.
  f.ui.leaveAdvanced();
  assert.equal(f.storage.get('nativeUiFeature'), 'settings');
  assert.equal(f.ui.backNative(), true);
  assert.equal(f.storage.get('nativeUiScreen'), 'config');
  f.ui.showAllFeatures();
  assert.equal(f.ui.backNative(), true);
  assert.equal(f.storage.get('nativeUiScreen'), 'config');
  assert.equal(f.storage.get('nativeUiDiscardRequested'), 1);
  assert.equal(f.calls.filter(([method]) => method === 'setCapture').length, 0);
  f.ui.stop();
});

test('QR preview consumes the native encoder matrix without encoding its transport JSON', () => {
  const { NativeQrCodec } = setup().load('../nativeui/NativeQrCodec');
  const rows = Array.from({ length: 21 }, (_, y) => Array.from({ length: 21 }, (_, x) => (x + y) % 2).join(''));
  const result = NativeQrCodec.parse(JSON.stringify({ size: 21, rows }));
  assert.equal(result.size, 21);
  assert.deepEqual(result.rows, rows);
  assert.equal(NativeQrCodec.parse(JSON.stringify({ size: 177, rows: Array(177).fill('1'.repeat(177)) })).size, 177);
});

test('QR preview rejects malformed sizes, truncated rows and non-binary cells', () => {
  const { NativeQrCodec } = setup().load('../nativeui/NativeQrCodec');
  for (const value of [null, {}, { size: 22, rows: Array(22).fill('0'.repeat(22)) },
    { size: 181, rows: Array(181).fill('0'.repeat(181)) }, { size: 21, rows: [] },
    { size: 21, rows: Array(21).fill('0'.repeat(20)) }, { size: 21, rows: Array(21).fill('x'.repeat(21)) },
    { size: 21, rows: Array(21).fill(null) }]) {
    assert.throws(() => NativeQrCodec.parse(JSON.stringify(value)));
  }
  assert.throws(() => NativeQrCodec.parse('x'.repeat(65537)));
});

test('display palette keeps accent text readable on dark surfaces and selects readable button text', () => {
  const { NativeUiPalette } = setup().load('../nativeui/NativeUiPalette');
  function luminance(color) {
    const rgb = color.slice(-6).match(/../g).map(value => parseInt(value, 16) / 255);
    const linear = rgb.map(value => value <= 0.04045 ? value / 12.92 : ((value + .055) / 1.055) ** 2.4);
    return linear[0] * .2126 + linear[1] * .7152 + linear[2] * .0722;
  }
  const ratio = (first, second) => (Math.max(luminance(first), luminance(second)) + .05) /
    (Math.min(luminance(first), luminance(second)) + .05);
  const rgb = color => color.slice(-6).match(/../g).map(value => parseInt(value, 16));
  const hex = channels => '#' + channels.map(value => value.toString(16).padStart(2, '0')).join('');
  for (const dark of [false, true]) {
    const track = dark ? '#FF262B33' : '#FFECF0F6';
    const background = rgb(track);
    for (const saved of ['#FF4A6CF7', '#FF000000', '#FFFF0000', '#FFFFFF00', '#FFFFFFFF']) {
      const accent = NativeUiPalette.accent(saved, dark);
      assert.ok(ratio(accent, track) >= 4.5, `${saved} on ${track}`);
      assert.ok(ratio(accent, dark ? '#FF17191E' : '#FFFFFFFF') >= 4.5, `${saved} on card`);
      const tint = hex(rgb(accent).map((value, index) => Math.round(value * .1 + background[index] * .9)));
      assert.ok(ratio(accent, tint) >= 4.5, `${saved} on its 10% accent tint ${tint}`);
      assert.ok(ratio(NativeUiPalette.onAction(accent), accent) >= 4.5, `${saved} action text`);
    }
  }
});

test('theme display changes survive snapshot refresh without modifying the saved accent', () => {
  const f = setup();
  const appearance = { theme: 'system', locale: '', accent: '#FF4A6CF7', bottomNavigation: true, pausedCount: 0 };
  const value = JSON.stringify({ ...snapshot(), presentation: appearance });
  f.ui.apply(value);
  f.ui.setSurfaceColor(0xFF17191E);
  const darkAccent = f.storage.get('nativeUiAccent');
  assert.notEqual(darkAccent, appearance.accent);
  f.ui.apply(value);
  assert.equal(f.storage.get('nativeUiAccent'), darkAccent);
  // The filled action button follows the adapted accent on a dark surface.
  assert.equal(f.storage.get('nativeUiAction'), darkAccent);
  assert.equal(f.storage.get('nativeUiConfiguredAccent'), appearance.accent);
  assert.equal(JSON.parse(f.storage.get('nativeUiAppearance')).accent, appearance.accent);
  f.ui.setSurfaceColor(0xFFF7F8FA);
  const lightAccent = f.storage.get('nativeUiAccent');
  assert.notEqual(lightAccent, appearance.accent);
  assert.equal(f.storage.get('nativeUiConfiguredAccent'), appearance.accent);
  // The filled action uses the same accessible light-mode display color.
  assert.equal(f.storage.get('nativeUiAction'), lightAccent);
});

test('row search and metadata caches survive reads and invalidate when visible fields change', () => {
  const f = setup();
  f.ui.apply(JSON.stringify(snapshot()));
  const row = f.storage.get('nativeUiItems')[0];
  const originalIndex = row.searchIndex();
  assert.match(originalIndex, /get example\.test \/ http:\/\/example\.test\/ 200/);
  assert.equal(row.searchIndex(), originalIndex);
  const originalMetadata = row.metadataText();
  assert.equal(originalMetadata, '10 B');
  assert.equal(row.metadataText(), originalMetadata);

  const updated = snapshot();
  updated.items[0].path = '/changed';
  updated.items[0].bytes = 2048;
  f.ui.apply(JSON.stringify(updated));
  assert.match(row.searchIndex(), /^get example\.test \/changed http:\/\/example\.test\/ 200 ok/);
  assert.notEqual(row.searchIndex(), originalIndex);
  assert.match(row.metadataText(), /2\.0 KB/);
  assert.notEqual(row.metadataText(), originalMetadata);

  const untouched = snapshot();
  untouched.total = 99;
  f.ui.apply(JSON.stringify(untouched));
  assert.equal(row.searchIndex(), row.searchIndex());
  assert.equal(row.metadataText(), row.metadataText());
});

test('traffic timestamps show local clock time and preserve legacy display strings', () => {
  const { NativeTrafficFormat } = setup().load('../nativeui/NativeTrafficFormat');
  const date = new Date(2026, 10, 16, 7, 8, 9);
  assert.equal(NativeTrafficFormat.time(String(date.getTime())), '07:08:09');
  assert.equal(NativeTrafficFormat.time(String(date.getTime() / 1000)), '07:08:09');
  for (const value of ['', '12:34:56', 'pending', 'not-a-date']) assert.equal(NativeTrafficFormat.time(value), value);
});
