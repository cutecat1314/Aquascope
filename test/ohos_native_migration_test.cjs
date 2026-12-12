const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const {fixture} = require('./support/ohos_runtime.cjs');
function setup() {
  const f=fixture();const {NativeUiStore:ui}=f.load('../nativeui/NativeUiStore');
  const calls=[];ui.initialize();
  ui.bind({setMethodCallHandler(){},invokeMethod(method,args,reply){calls.push({method,args});reply.success(true);}});
  return {...f,ui,calls};
}
function state() { return {version:1,ready:true,fallback:false,running:false,busy:false,port:9099,total:0,confirmClear:true,error:'',items:[]}; }

test('settings drill-down and back restore the complete native route stack',()=>{
  const f=setup();f.ui.showAllFeatures();f.ui.openFeature('settings');f.ui.openFeature('network');
  for(const expected of ['settings','features']) {
    f.ui.leaveAdvanced();assert.equal(f.storage.get('nativeUiFeature'),expected);assert.equal(f.storage.get('nativeUiScreen'),'advanced');
  }
  f.ui.leaveAdvanced();assert.equal(f.storage.get('nativeUiScreen'),'capture');
  assert(f.calls.every(c=>['releaseAdvanced','releaseLibrary'].includes(c.method)));f.ui.dispose();
});
test('archive detail and more actions return to the same history session',()=>{
  const f=setup();f.ui.openFeature('records','','session-123');f.ui.openDetails('archive-alias');
  f.ui.openFeature('requestActions','archive-alias');f.ui.leaveAdvanced();
  assert.equal(f.storage.get('nativeUiScreen'),'detail');assert.equal(f.storage.get('nativeUiDetailId'),'archive-alias');
  f.ui.pop();assert.equal(f.storage.get('nativeUiFeature'),'records');assert.equal(f.storage.get('nativeUiSeedTarget'),'session-123');
  f.ui.dispose();
});
test('reactive route observers see the destination screen before a restored feature',()=>{
  const f=setup();const updates=[];const set=f.storage.set;
  f.storage.set=(key,value)=>{const result=set(key,value);if(key==='nativeUiFeature')updates.push(f.storage.get('nativeUiScreen'));return result;};
  f.ui.openFeature('records','','session');f.ui.openDetails('archive');f.ui.openFeature('requestActions','archive');
  f.ui.leaveAdvanced();
  assert.equal(updates.at(-1),'detail','hidden editor must not load records while returning to request detail');
  f.ui.dispose();
});
test('persisted appearance and pending breakpoint count reach native reactive state',()=>{
  const f=setup();
  f.ui.apply(JSON.stringify({...state(),presentation:{theme:'dark',locale:'pt-BR',accent:'#FF009988',bottomNavigation:false,pausedCount:3}}));
  assert.notEqual(f.storage.get('nativeUiAccent'),'#FF009988');
  assert.equal(f.storage.get('nativeUiConfiguredAccent'),'#FF009988');
  assert.match(f.storage.get('nativeUiAccent'),/^#FF[0-9A-F]{6}$/);
  assert.equal(f.storage.get('nativeUiTint'),'#1A'+f.storage.get('nativeUiAccent').slice(3));
  assert.equal(f.storage.get('nativeUiBottomNavigation'),false);assert.equal(f.storage.get('nativeUiPausedCount'),3);
  assert.equal(JSON.parse(f.storage.get('nativeUiAppearance')).locale,'pt-BR');f.ui.dispose();
});
test('invalid appearance cannot partially replace displayed native preferences',()=>{
  const f=setup();const presentation={theme:'dark',locale:'zh-CN',accent:'#FF009988',bottomNavigation:true,pausedCount:0};
  f.ui.apply(JSON.stringify({...state(),presentation}));const before=f.storage.get('nativeUiAppearance');
  for(const change of [{accent:'javascript:red'},{locale:1},{theme:'blue'},{pausedCount:-1}]) {
    assert.throws(()=>f.ui.apply(JSON.stringify({...state(),presentation:{...presentation,...change}})));
    assert.equal(f.storage.get('nativeUiAppearance'),before);
  }
  f.ui.dispose();
});
test('visible ArkUI controls never request legacy Flutter navigation',()=>{
  const dir='ohos/entry/src/main/ets/nativeui';
  for(const name of fs.readdirSync(dir).filter(name=>name.endsWith('.ets')&&name!=='NativeUiStore.ets')) {
    assert.doesNotMatch(fs.readFileSync(`${dir}/${name}`,'utf8'),/perform\('(?:openRequest|openSection|openFeature)'/,name);
  }
});
test('code highlighter recognizes escaped strings, comments and keywords without changing source',()=>{
  const f=fixture();const {NativeCodeCodec:code}=f.load('../nativeui/NativeCodeCodec');
  const source='const text = "brace { escaped \\""; // ignore }\nreturn 42;';const before=source;
  const tokens=code.tokens(source);assert(tokens.length>=4);assert(tokens.every(t=>t.start>=0&&t.end>t.start&&t.end<=source.length));
  assert.equal(source,before);assert.equal(source.slice(tokens[0].start,tokens[0].end),'const');
});
test('native folding ignores delimiters inside strings/comments and retains full editable source',()=>{
  const f=fixture();const {NativeCodeCodec:code}=f.load('../nativeui/NativeCodeCodec');
  const source='function f() {\n  const value = "}";\n  // } ignored\n  return [1, 2];\n}\nf();';
  const folded=code.folded(source);assert.match(folded,/3 lines/);assert(folded.endsWith('}\nf();'));
  const editor=fs.readFileSync('ohos/entry/src/main/ets/nativeui/NativeCodeEditor.ets','utf8');
  assert.match(editor,/RichEditor\(/);assert.match(editor,/Text\(NativeCodeCodec.folded\(this.text\)\)/);
  assert.doesNotMatch(editor,/this.text\s*=\s*NativeCodeCodec.folded/);
});
