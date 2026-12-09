const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/native_runtime.cjs');

function setup(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'aquascope-ca-files-'));
  t.after(() => fs.rmSync(root, {recursive:true,force:true}));
  fs.mkdirSync(path.join(root,'exports'));
  fs.mkdirSync(path.join(root,'module'));
  const f = fixture(), calls=[];
  let selection=[], destination=[], failure='', options;
  f.stubs['@kit.AbilityKit']={UIAbility:class {}};
  f.stubs['@kit.ArkUI']={}; f.stubs['@kit.NetworkKit']={}; f.stubs['@ohos.pasteboard']={};
  f.stubs['@kit.ArkTS']={util:{TextEncoder:class { encodeInto(text){return new TextEncoder().encode(text);} }}};
  f.stubs['../vpn/VpnState']={}; f.stubs['../platform/OhosServices']={};
  f.stubs['../platform/OhosBackground']={}; f.stubs['../nativeui/NativeUiStore']={};
  f.stubs['../backend/runtime/CoreRuntime']={CoreRuntime:class {}};
  f.stubs['../backend/native/NativeCore']={NativeCore:{async invokeAsync(method,payload) {
    const q=JSON.parse(payload); calls.push(q);
    if (failure) return {ok:false,error:failure};
    if(method==='exportBody'||method==='exportHar') {
      fs.writeFileSync(q.targetPath,Buffer.from([48,0,255,128]));return {ok:true,output:''};
    }
    if(q.feature==='history') {
      if(q.action==='history_export') fs.writeFileSync(q.target,'{"log":{"entries":[],"comment":"测试"}}');
      return {ok:true,output:'history-metadata'};
    }
    if(q.feature!=='certificates')return {ok:true,output:JSON.stringify({version:1,feature:q.feature,fields:[],actions:[],items:[],output:q.action==='export'?'[{"name":"测试","enabled":false}]':'',token:'',target:'',route:'',routeTarget:'',selected:-1,offset:0,total:0,connected:false})};
    if(q.action.startsWith('export')) fs.writeFileSync(q.target,Buffer.from([48,0,255,128]));
    return {ok:true,output:'public-metadata'};
  }}};
  const io={
    OpenMode:{READ_ONLY:1,READ_WRITE:2,TRUNC:4},
    mkdirSync:(p,recursive=false)=>fs.mkdirSync(p,{recursive}),
    accessSync:p=>fs.existsSync(p), unlinkSync:p=>fs.unlinkSync(p),
    openSync:(p,mode)=>({fd:fs.openSync(p,mode===1?'r':'w+')}),closeSync:file=>fs.closeSync(file.fd),
    statSync:p=>typeof p==='number'?fs.fstatSync(p):fs.statSync(p),
    readTextSync:p=>fs.readFileSync(p,'utf8'),
    copyFile:async(fd,p)=>fs.writeFileSync(p,fs.readFileSync(fd)),
    readSync:(fd,buffer)=>fs.readSync(fd,new Uint8Array(buffer)),
    // Exercise short writes as well as binary bytes.
    writeSync:(fd,buffer)=>fs.writeSync(fd,new Uint8Array(buffer).subarray(0,2)),
    rmdirSync:p=>{assert.ok(path.resolve(p).startsWith(path.resolve(root)+path.sep));fs.rmSync(p,{recursive:true});},
  };
  f.stubs['@kit.CoreFileKit']={fileIo:io,fileUri:{FileUri:class {constructor(p){this.name=path.basename(p);}}},picker:{
    DocumentSelectOptions:class {},DocumentSaveOptions:class {},DocumentViewPicker:class {
      async select(value){options=value;return selection;}
      async save(value){options=value;return destination;}
    },
  }};
  const Ability=f.load('../entryability/EntryAbility').default;
  const ability=new Ability(); ability.context={filesDir:root+'/module',getApplicationContext:()=>({filesDir:root})};
  const run=(action,fields=[])=>ability.certificateFile(JSON.stringify({feature:'certificates',action,fields}));
  const config=(feature,action)=>ability.configurationFile(JSON.stringify({feature,action,fields:[]}));
  const history=action=>ability.historyFile(JSON.stringify({feature:'history',action,token:'a'.repeat(64)}));
  const body=method=>ability.exportNativeFile(method,JSON.stringify({id:'request-1',side:'response'}));
  return {root,calls,run,config,history,body,io,options:()=>options,select:value=>selection=value,save:value=>destination=value,fail:value=>failure=value};
}
test('certificate exports preserve binary bytes and delete temporary private files',async t=>{
  const f=setup(t), destination=f.root+'/saved.crt';f.save([destination]);
  assert.equal(await f.run('export_ca'),'public-metadata');
  assert.deepEqual(fs.readFileSync(destination),Buffer.from([48,0,255,128]));
  assert.deepEqual(f.options().newFileNames,['aquascope-ca.crt']);
  assert.deepEqual(fs.readdirSync(f.root+'/exports'),[]);
});
test('certificate export cancellation never reports success and cleans temporary files',async t=>{
  const f=setup(t);
  assert.equal(await f.run('export_ca'),null);
  assert.equal(f.calls.length,1);
  assert.deepEqual(fs.readdirSync(f.root+'/exports'),[]);
});

test('configuration and rule file imports use the correct native document fields and remove temporary copies',async t=>{
  const f=setup(t),source=f.root+'/rules.json';fs.writeFileSync(source,'[{"url":"*.test/*","enabled":false}]');f.select([source]);
  await f.config('map','import');assert.equal(f.calls[0].fields[0].id,'rule');
  assert.equal(JSON.parse(f.calls[0].fields[0].value)[0].enabled,false);
  fs.writeFileSync(source,'{"port":9099,"future":{"keep":true}}');
  await f.config('network','import');assert.equal(f.calls[1].fields[0].id,'document');
  assert.deepEqual(fs.readdirSync(f.root+'/imports'),[]);
  fs.writeFileSync(source,'{invalid');await assert.rejects(f.config('map','import'));
  assert.equal(f.calls.length,2);assert.deepEqual(fs.readdirSync(f.root+'/imports'),[]);
});
test('configuration exports save UTF-8 JSON without presenting raw JSON as configuration UI',async t=>{
  const f=setup(t),destination=f.root+'/saved.json';f.save([destination]);
  const result=JSON.parse(await f.config('map','export'));
  assert.equal(result.output,'');assert.deepEqual(JSON.parse(fs.readFileSync(destination,'utf8')),[{name:'测试',enabled:false}]);
  assert.deepEqual(f.options().newFileNames,['aquascope-map.json']);
});
test('configuration picker cancellation leaves configuration untouched',async t=>{
  const f=setup(t);assert.equal(await f.config('map','import'),null);assert.equal(f.calls.length,0);
  assert.equal(await f.config('network','export'),null);
});

test('HAR imports pass private file paths without moving archive body bytes through the UI DTO',async t=>{
  const f=setup(t),source=f.root+'/sample.har';fs.writeFileSync(source,'{"log":{"entries":[]}}');f.select([source]);
  assert.equal(await f.history('history_import'),'history-metadata');
  assert.ok(f.calls[0].target.startsWith(f.root+'/imports/'));assert.equal(f.calls[0].fields,undefined);
  assert.deepEqual(fs.readdirSync(f.root+'/imports'),[]);
  f.fail('har_invalid');await assert.rejects(f.history('history_import'),/har_invalid/);
  assert.deepEqual(fs.readdirSync(f.root+'/imports'),[]);
});
test('HAR exports stream all native file bytes and clean temporary files on success or cancellation',async t=>{
  const f=setup(t),destination=f.root+'/saved.har';f.save([destination]);
  assert.equal(await f.history('history_export'),'history-metadata');
  assert.equal(JSON.parse(fs.readFileSync(destination,'utf8')).log.comment,'测试');
  assert.deepEqual(fs.readdirSync(f.root+'/exports'),[]);f.save([]);
  assert.equal(await f.history('history_export'),null);assert.deepEqual(fs.readdirSync(f.root+'/exports'),[]);
});
test('HAR selection size limit is checked before copying oversized source data',async t=>{
  const f=setup(t),source=f.root+'/large.har';const fd=fs.openSync(source,'w');fs.ftruncateSync(fd,67108865);fs.closeSync(fd);f.select([source]);
  await assert.rejects(f.history('history_import'),/selected_file_too_large/);assert.equal(f.calls.length,0);
  assert.deepEqual(fs.readdirSync(f.root+'/imports'),[]);
});

test('body and live capture exports keep their URI result and module staging through the shared document service',async t=>{
  const f=setup(t),destination=f.root+'/body.bin';f.save([destination]);
  assert.equal(await f.body('exportBody'),destination);
  assert.deepEqual(fs.readFileSync(destination),Buffer.from([48,0,255,128]));
  assert.deepEqual(f.options().newFileNames,['body.bin']);
  assert.ok(f.calls[0].targetPath.startsWith(f.root+'/module/exports/'));
  assert.deepEqual(fs.readdirSync(f.root+'/module/exports'),[]);
  f.save([]);assert.equal(await f.body('exportHar'),null);
  assert.deepEqual(fs.readdirSync(f.root+'/module/exports'),[]);
});

test('stream write failure closes both descriptors and removes the private native export',async t=>{
  const f=setup(t);f.save([f.root+'/failed.har']);
  let closed=0;const close=f.io.closeSync;f.io.closeSync=file=>{closed++;close(file);};f.io.writeSync=()=>0;
  await assert.rejects(f.history('history_export'),/file_write_failed/);
  assert.equal(closed,2);assert.deepEqual(fs.readdirSync(f.root+'/exports'),[]);
});
