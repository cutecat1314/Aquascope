const test=require('node:test');
const assert=require('node:assert/strict');
const {fixture,tick}=require('./support/native_runtime.cjs');
async function header(payload,port){
 const f=fixture(),sent=[];
 f.stubs['@kit.PerformanceAnalysisKit']={hilog:{info(){},warn(){},error(){},debug(){}}};
 f.stubs['@kit.CoreFileKit']={fileIo:{}};f.stubs['@kit.ArkTS']={util:{}};
 f.stubs['@kit.NetworkKit']={socket:{constructTCPSocketInstance:()=>({on(){},async connect(){},async close(){},async send(options){sent.push(Buffer.from(options.data).toString());}})}};
 const {VpnTunnel,VpnTunnelParams}=f.load('../vpn/VpnTunnel');
 const {VpnSession,VpnProtocol}=f.load('../vpn/VpnSession');
 const tunnel=new VpnTunnel({},new VpnTunnelParams());
 const session=new VpnSession(VpnProtocol.TCP,0x0a000002,12345,0x7f000001,port);session.addSendingData(payload);tunnel.sessions.set(session.key,session);tunnel.initProxyConnect(session);await tick();return sent[0];
}
test('VPN preserves custom destination port and explicitly marks HTTP within CONNECT',async()=>{
 const bytes=new TextEncoder().encode('GET / HTTP/1.1\r\nHost: native.test\r\n\r\n');const sent=await header(bytes,8080);
 assert.match(sent,/^CONNECT 127\.0\.0\.1:8080 HTTP\/1\.1/);assert.match(sent,/X-Aquascope-Transport: http\r\n/);
});
test('VPN marks TLS separately from plaintext HTTP without loading an archived engine',async()=>{
 const bytes=new Uint8Array(47);bytes[0]=0x16;bytes[1]=3;bytes[4]=42;bytes[5]=1;bytes[9]=3;const sent=await header(bytes,443);
 assert.match(sent,/X-Aquascope-Transport: tls\r\n/);
});
