const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { fixture } = require('./support/native_runtime.cjs');
const { NativeAdvancedCodec: codec } = fixture().load('../nativeui/NativeAdvancedModels');
const state = (feature = 'http') => ({ version: 1, feature, fields: [], actions: [], items: [],
  output: '', token: '', selected: -1, offset: 0, total: 0, connected: false });
const field = (id, value, kind = 'text') => ({ id, value, kind, label: id, choices: [], choiceLabels: [] });
const parse = value => codec.parse(JSON.stringify(value), value.feature);

test('history presentation uses local time titles and keeps archive and request paging separate', () => {
  const {NativeHistoryCodec:c}=fixture().load('../nativeui/NativeHistoryModels');
  const archive={token:'a'.repeat(64),name:'native-legacy.har',createdAt:1710000000000,count:52,bytes:12345};
  const request={index:50,time:'2026-11-17T01:02:03.456Z',method:'GET',url:'https://example.test',status:200,duration:12};
  const value={version:1,feature:'history',mode:'requests',archives:[],requests:[request],archive,record:null,offset:50,total:52,hasMore:false,skipped:0};
  assert.deepEqual(c.parse(JSON.stringify(value)),value);
  assert.match(c.time(archive.createdAt),/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/);
  assert.match(c.time(request.time,true),/\.456$/);assert.equal(c.time('invalid'),'—');assert.equal(c.time(0),'—');
  assert.equal(c.size(12345),'12.1 KB');assert.equal(c.size(-1),'—');
  assert.throws(()=>c.parse(JSON.stringify({...value,archive:{...archive,token:'path'}})));
  assert.throws(()=>c.parse(JSON.stringify({...value,offset:-1})));
  assert.throws(()=>c.parse(JSON.stringify({...value,requests:new Array(51).fill(request)})));
});

test('archived details retain repeated headers and explicit body preview limits', () => {
  const {NativeHistoryCodec:c}=fixture().load('../nativeui/NativeHistoryModels');
  const archive={token:'a'.repeat(64),name:'legacy',createdAt:1,count:1,bytes:1};
  const body={text:'content',kind:'text',truncated:true};
  const record={index:0,time:'2026-11-17T00:00:00Z',method:'GET',url:'https://example.test',status:200,duration:1,requestHeaders:[],responseHeaders:[{name:'Set-Cookie',value:'a=1'},{name:'Set-Cookie',value:'b=2'}],requestBody:body,responseBody:body,headersLimited:false};
  const value={version:1,feature:'history',mode:'record',archives:[],requests:[],archive,record,offset:0,total:1,hasMore:false,skipped:0};
  assert.deepEqual(c.parse(JSON.stringify(value)).record.responseHeaders,record.responseHeaders);
  assert.equal(c.parse(JSON.stringify(value)).record.responseBody.truncated,true);
  assert.throws(()=>c.parse(JSON.stringify({...value,record:{...record,responseBody:{...body,text:'x'.repeat(65537)}}})));
});

test('about version comes from installed bundle metadata and fails visibly for unavailable metadata', async () => {
  const f=fixture();let flags;
  f.stubs['@kit.AbilityKit']={bundleManager:{BundleFlag:{GET_BUNDLE_INFO_WITH_APPLICATION:1},async getBundleInfoForSelf(value){flags=value;return {versionName:'2.3.4-test',versionCode:2345};}}};
  const {NativeAboutInfo}=f.load('../nativeui/NativeAboutInfo');
  const license=fs.readFileSync(path.join(__dirname,'../LICENSE'),'utf8');
  const readable=NativeAboutInfo.readableLicense(license);
  assert.equal(readable.replace(/\s+/g,' ').trim(),license.replace(/\s+/g,' ').trim());
  assert.ok(readable.startsWith('Apache License\nVersion 2.0'));
  const version=await NativeAboutInfo.load();assert.equal(flags,1);assert.equal(version.display(),'2.3.4-test (2345)');
  f.stubs['@kit.AbilityKit'].bundleManager.getBundleInfoForSelf=async()=>({versionName:'',versionCode:0});
  await assert.rejects(NativeAboutInfo.load(),/invalid_app_version/);
  f.stubs['@kit.AbilityKit'].bundleManager.getBundleInfoForSelf=async()=>{throw new Error('unavailable');};
  await assert.rejects(NativeAboutInfo.load(),/unavailable/);
});

test('certificate page reads only validated public metadata', () => {
  const { NativeCertificateCodec } = fixture().load('../nativeui/NativeCertificateModels');
  const info={subject:'CN=Aquascope',issuer:'CN=Aquascope',validFrom:'from',validTo:'to',sha256:'a'.repeat(64),valid:true,canRestore:false};
  const value={...state('certificates'),output:JSON.stringify(info)};
  assert.deepEqual(NativeCertificateCodec.parse(JSON.stringify(value)),info);
  for (const output of ['-----BEGIN PRIVATE KEY-----','null',JSON.stringify({...info,sha256:''})]) {
    assert.throws(()=>NativeCertificateCodec.parse(JSON.stringify({...value,output})));
  }
});

test('native forms preserve unknown and nested fields while retaining wildcard and script text', () => {
  const { NativeFormCodec } = fixture().load('../nativeui/NativeFormCodec');
  const raw = JSON.stringify({ enabled: true, url: 'https://example.com/*?x=1', itemPath: 'keep.json', future: { enabled: false, list: [1,2] } });
  const changed = JSON.parse(NativeFormCodec.write(raw, 'map', 'url', 'https://*.example.com/a\\?b=*'));
  assert.equal(changed.url, 'https://*.example.com/a\\?b=*');
  assert.equal(changed.itemPath, 'keep.json');
  assert.deepEqual(changed.future, { enabled: false, list: [1,2] });
  const script = "function onRequest(ctx, req) {\n  req.body = 'a\\nb';\n  return req;\n}\n";
  const doc = JSON.parse(NativeFormCodec.write('{"urls":["*"],"scriptPath":"keep.js"}', 'scripts', 'script', script));
  assert.equal(doc.script, script); assert.equal(doc.scriptPath, 'keep.js'); assert.deepEqual(doc.urls, ['*']);
});

test('settings forms validate port and color before sending and preserve authentication configuration', () => {
  const { NativeFormCodec } = fixture().load('../nativeui/NativeFormCodec');
  const raw = JSON.stringify({ port: 9099, externalProxy: { host: 'proxy.test', port: 8080, password: 'unchanged' }, future: 42 });
  const changed = JSON.parse(NativeFormCodec.write(raw, 'network', 'port', '9100'));
  assert.equal(changed.port, 9100); assert.deepEqual(changed.externalProxy, JSON.parse(raw).externalProxy); assert.equal(changed.future, 42);
  for (const port of ['', '0', '65536', '1.5', 'abc']) assert.throws(() => NativeFormCodec.write(raw, 'network', 'port', port));
  assert.throws(() => NativeFormCodec.write('{}', 'preferences', 'accent', '#123'));
  assert.throws(() => NativeFormCodec.write('{}', 'network', 'unknown', 'x'));
  assert.throws(() => NativeFormCodec.object('[]'));
  assert.throws(() => NativeFormCodec.object('null'));
  assert.equal(JSON.parse(NativeFormCodec.write('{}', 'network', 'enableSsl', 'true')).enableSsl, true);
  const pretty = '{\n  "port": 9099,\n  "enableSsl": true\n}';
  assert.equal(NativeFormCodec.write(pretty, 'network', 'enableSsl', 'true'), pretty);
  assert.equal(NativeFormCodec.write(pretty, 'network', 'port', '9099'), pretty);
});

test('native configuration forms cover advanced fields without JSON editors', () => {
  const { NativeFormCodec:c } = fixture().load('../nativeui/NativeFormCodec');
  for (const feature of ['block','breakpoint','rewrite','map','crypto','scripts','hosts','environment','weakNetwork','settings','network','preferences','domains','apps','clientCertificates','reports','remote','highlight']) {
    const raw=['reports','remote'].includes(feature)?'[]':'{}';
    assert.ok(c.rows(raw,feature).length>0,feature);
    assert.ok(c.rows(raw,feature).every(row=>row.kind!=='json'),feature);
  }
  const form=fs.readFileSync(path.join(__dirname,'../ohos/entry/src/main/ets/nativeui/NativeDocumentForm.ets'),'utf8');
  assert.doesNotMatch(form,/native_form_advanced|this\.advanced/);
});

test('upstream proxy form edits nested credentials without erasing authentication or future keys', () => {
  const { NativeFormCodec:c } = fixture().load('../nativeui/NativeFormCodec');
  let raw=JSON.stringify({port:9099,externalProxy:{enabled:false,host:'proxy.test',port:8080,username:'alice',password:'keep',future:42},future:{keep:true}});
  const set=(p,v)=>{const row=c.rows(raw,'network').find(r=>JSON.stringify(r.path)===JSON.stringify(p));assert.ok(row);raw=c.write(raw,'network',row.id,v);};
  set(['externalProxy','password'],'new-secret');set(['externalProxy','port'],'8443');
  assert.deepEqual(JSON.parse(raw).externalProxy,{enabled:false,host:'proxy.test',port:8443,username:'alice',password:'new-secret',future:42});
  assert.deepEqual(JSON.parse(raw).future,{keep:true});
  set(['externalProxy','port'],'');assert.equal(JSON.parse(raw).externalProxy.port,undefined);
  const port=c.rows(raw,'network').find(r=>r.path.join('.')==='externalProxy.port');
  assert.throws(()=>c.write(raw,'network',port.id,'65536'));
  raw=JSON.stringify({port:9099,externalProxy:null});set(['externalProxy','enabled'],'true');
  assert.equal(JSON.parse(raw).externalProxy.enabled,true);
  assert.equal(c.valid(raw,'network'),false);
  set(['externalProxy','host'],'127.0.0.1');set(['externalProxy','port'],'8080');
  assert.equal(c.valid(raw,'network'),true);
});

test('map headers retain repeated values, support renaming, deletion and body editing', () => {
  const { NativeFormCodec:c } = fixture().load('../nativeui/NativeFormCodec');
  let raw=JSON.stringify({url:'https://*.example/a\\?b=*',itemPath:'keep.json',item:{headers:{'Set-Cookie':['a=1','b=2'],'X.Old':'keep'},body:'before',statusCode:201,future:7}});
  const cookie=c.rows(raw,'map').find(r=>r.path.join('.')==='item.headers.Set-Cookie'&&r.kind==='lines');
  assert.equal(c.read(raw,cookie),'a=1\nb=2');
  raw=c.write(raw,'map',cookie.id,'a=1\nb=2\nc=3');
  const rename=c.rows(raw,'map').find(r=>r.kind==='pairKey'&&r.path.at(-1)==='X.Old');
  assert.throws(()=>c.write(raw,'map',rename.id,'Set-Cookie'));
  raw=c.write(raw,'map',rename.id,'X.New');
  const body=c.rows(raw,'map').find(r=>r.path.join('.')==='item.body');raw=c.write(raw,'map',body.id,'line1\nline2');
  const doc=JSON.parse(raw);
  assert.deepEqual(doc.item.headers,{'Set-Cookie':['a=1','b=2','c=3'],'X.New':'keep'});
  assert.equal(doc.item.body,'line1\nline2');assert.equal(doc.item.future,7);assert.equal(doc.itemPath,'keep.json');
  assert.equal(doc.url,'https://*.example/a\\?b=*');
});

test('rewrite operation list preserves execution order and legacy flat values', () => {
  const { NativeFormCodec:c } = fixture().load('../nativeui/NativeFormCodec');
  let raw=JSON.stringify({url:'*',items:[{type:'updateHeader',values:{key:'A',value:'one',future:true}},{type:'updateBody',key:'x',value:'old',useRegex:false}]});
  const value=c.rows(raw,'rewrite').find(r=>r.path.join('.')==='items.1.value');
  raw=c.write(raw,'rewrite',value.id,'new');
  const entry=c.rows(raw,'rewrite').find(r=>r.kind==='entry'&&r.path.join('.')==='items.1');
  raw=c.mutate(raw,'rewrite',entry.id,'up');
  assert.equal(JSON.parse(raw).items[0].value,'new');assert.equal(JSON.parse(raw).items[1].values.future,true);
  const list=c.rows(raw,'rewrite').find(r=>r.kind==='collection'&&r.path.join('.')==='items');raw=c.mutate(raw,'rewrite',list.id,'add');
  assert.equal(JSON.parse(raw).items.length,3);
  const added=c.rows(raw,'rewrite').find(r=>r.kind==='entry'&&r.path.join('.')==='items.2');raw=c.mutate(raw,'rewrite',added.id,'delete');
  assert.equal(JSON.parse(raw).items.length,2);
});

test('variables, URL lists, crypto and weak-network forms retain native value types', () => {
  const { NativeFormCodec:c } = fixture().load('../nativeui/NativeFormCodec');
  let raw='{"id":"existing","name":"local","variables":[]}';
  const list=c.rows(raw,'environment').find(r=>r.kind==='collection');raw=c.mutate(raw,'environment',list.id,'add');
  const key=c.rows(raw,'environment').find(r=>r.path.join('.')==='variables.0.key');raw=c.write(raw,'environment',key.id,'TOKEN');
  assert.equal(JSON.parse(raw).variables[0].enabled,true);assert.equal(JSON.parse(raw).id,'existing');
  assert.deepEqual(JSON.parse(c.write('{}','scripts','urls','https://*.test/*\nhttp://example/a\\?x=*')).urls,['https://*.test/*','http://example/a\\?x=*']);
  const length=c.rows('{}','crypto').find(r=>r.path.join('.')==='config.keyLength');
  assert.equal(JSON.parse(c.write('{}','crypto',length.id,'256')).config.keyLength,256);
  assert.equal(JSON.parse(c.write('{}','weakNetwork','failureRate','0.25')).failureRate,0.25);
  for(const value of ['-1','1.1','NaN','']) assert.throws(()=>c.write('{"failureRate":0}','weakNetwork','failureRate',value));
});

test('report lists keep array storage and preserve unknown fields when editing an entry', () => {
  const { NativeFormCodec:c } = fixture().load('../nativeui/NativeFormCodec');
  let raw='[{"name":"one","serverUrl":"https://example.test","future":42}]';
  const row=c.rows(raw,'reports').find(r=>r.path.join('.')==='0.serverUrl');raw=c.write(raw,'reports',row.id,'https://other.test');
  assert.ok(Array.isArray(JSON.parse(raw)));assert.equal(JSON.parse(raw)[0].future,42);
  const root=c.rows('{}','reports').find(r=>r.kind==='collection');raw=c.mutate('{}','reports',root.id,'add');
  assert.ok(Array.isArray(JSON.parse(raw)));assert.equal(JSON.parse(raw)[0].enabled,true);
  assert.throws(()=>c.rows('{"unexpected":{"keep":42}}','reports'));
});

test('highlight settings preserve old JSON-string preference encoding and numeric colors', () => {
  const { NativeFormCodec:c } = fixture().load('../nativeui/NativeFormCodec');
  let raw=JSON.stringify({highlightEnabled:true,highlightKeywords:JSON.stringify({'token':4294901760}),future:42});
  const row=c.rows(raw,'highlight').find(r=>r.path.join('.')==='highlightKeywords.token'&&r.kind==='number');
  assert.equal(c.read(raw,row),'4294901760');raw=c.write(raw,'highlight',row.id,'4278190335');
  assert.equal(typeof JSON.parse(raw).highlightKeywords,'string');
  assert.deepEqual(JSON.parse(JSON.parse(raw).highlightKeywords),{token:4278190335});assert.equal(JSON.parse(raw).future,42);
  const preferences=JSON.stringify({theme:'system',highlightKeywords:'legacy-invalid-json'});
  assert.equal(JSON.parse(c.write(preferences,'preferences','theme','dark')).highlightKeywords,'legacy-invalid-json');
});

test('HTTP response presentation retains repeated headers and body text without interpreting export output', () => {
  const { NativeHttpResult } = fixture().load('../nativeui/NativeHttpResult');
  const value = { status: 200, reason: 'OK', headers: [{name:'Set-Cookie',value:'a=1'},{name:'Set-Cookie',value:'b=2'}], body: '{"ok":true}\n' };
  assert.deepEqual(NativeHttpResult.parse(JSON.stringify(value)), value);
  for (const invalid of ['curl --url test', 'null', '{}', JSON.stringify({...value,status:0}), JSON.stringify({...value,headers:[{name:'X',value:1}]})]) {
    assert.throws(() => NativeHttpResult.parse(invalid));
  }
});

test('all 44 ArkTS features agree with the native C++ contract', () => {
  const contract = JSON.parse(fs.readFileSync(path.join(__dirname, '../contracts/feature-actions.json')));
  assert.equal(contract.features.length, 44);
  assert.deepEqual([...codec.features].sort(), contract.features.map(f => f.feature).sort());
  for (const feature of codec.features) assert.equal(parse(state(feature)).feature, feature);
});
test('editor preserves multiline code, JSON and secret values', () => {
  const data = state('javascript');
  data.fields = [field('code', 'const x = 1;\nconsole.log("中文");', 'code'),
    field('nested', '{"a":[1,{"b":true}]}', 'json'), field('key', '••••••', 'secret')];
  assert.deepEqual(parse(data).fields, data.fields);
});
test('editor rejects stale feature/version and duplicate field identity', () => {
  assert.throws(() => codec.parse(JSON.stringify(state('http')), 'javascript'));
  assert.throws(() => parse({ ...state(), version: 2 }));
  assert.throws(() => parse({ ...state(), fields: [field('x', '1'), field('x', '2')] }));
});
test('editor enforces output and transport boundaries', () => {
  assert.equal(parse({ ...state(), output: 'x'.repeat(512 * 1024) }).output.length, 512 * 1024);
  assert.throws(() => parse({ ...state(), output: 'x'.repeat(512 * 1024 + 1) }));
  assert.throws(() => codec.parse(' '.repeat(4 * 1024 * 1024 + 1), 'http'));
});
test('typed toggles and choice labels reject malformed input', () => {
  assert.throws(() => parse({ ...state(), fields: [field('enabled', 'yes', 'bool')] }));
  const choice = { ...field('mode', 'a', 'choice'), choices: ['a'], choiceLabels: ['A', 'B'] };
  assert.throws(() => parse({ ...state(), fields: [choice] }));
  assert.equal(parse({ ...state(), fields: [field('enabled', 'true', 'bool')] }).fields[0].value, 'true');
});
test('pagination rejects inconsistent offsets and selected rows', () => {
  for (const invalid of [{ offset: 2, total: 1 }, { selected: 0, total: 0 },
    { total: -1 }, { offset: 0.5 }]) assert.throws(() => parse({ ...state(), ...invalid }));
  const row = { id: '1', title: 'entry', detail: '', enabled: true };
  assert.throws(() => parse({ ...state(), items: [row, row] }));
});
test('native routing accepts detail identity and rejects unknown destinations', () => {
  assert.equal(parse({ ...state(), route: 'detail', routeTarget: 'stable-id' }).routeTarget, 'stable-id');
  assert.throws(() => parse({ ...state(), route: 'unknown-route' }));
});

test('surge rules and plugins expose structured native forms', () => {
  const { NativeFormCodec } = fixture().load('../nativeui/NativeFormCodec');
  const rule = JSON.parse(NativeFormCodec.write(
    '{"type":"DOMAIN-SUFFIX","value":"example.com","policy":"DIRECT","enabled":true}',
    'surge', 'policy', 'REJECT'));
  assert.equal(rule.policy, 'REJECT');
  assert.equal(rule.value, 'example.com');
  const rows = NativeFormCodec.rows(
    '{"enabled":true,"name":"Demo","module":"[Rule]","files":{"main.js":"$done({})"}}', 'plugin');
  assert.ok(rows.some((row) => row.id === 'module'));
  assert.ok(rows.some((row) => row.id === 'files'));
});
