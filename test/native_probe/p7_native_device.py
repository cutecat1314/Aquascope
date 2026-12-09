"""Opt-in device probe. Requires P6, an authorized phone and an active native MCP/VPN.
Credentials remain in process memory and never enter command arguments or reports.
"""
import argparse,base64,http.client,http.server,json,os,ssl,subprocess,threading,time
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--hdc',required=True);p.add_argument('--device',required=True);p.add_argument('--ca',required=True);p.add_argument('--out',required=True);a=p.parse_args()
bundle='com.aquascope.app';checks=[]
def hdc(*args):return subprocess.check_output([a.hdc,'-t',a.device,*args],stderr=subprocess.STDOUT,text=True,encoding='utf-8')
def check(ok,label):
 checks.append({'check':label,'passed':bool(ok)});print(('PASS ' if ok else 'FAIL ')+label,flush=True)
 if not ok:raise AssertionError(label)
prefs=json.loads(hdc('shell','-b',bundle,'cat','data/storage/el2/base/files/ui_config.json'));token=prefs['nativeMcp']['token']
def rpc(method,params=None,auth=True):
 connection=http.client.HTTPConnection('127.0.0.1',19127,timeout=40)
 data=json.dumps({'jsonrpc':'2.0','id':1,'method':method,'params':params or {}}).encode();headers={'Content-Type':'application/json'}
 if auth:headers['Authorization']='Bearer '+token
 connection.request('POST','/mcp',body=data,headers=headers);response=connection.getresponse();status=response.status;body=response.read();connection.close();return status,json.loads(body) if body else None
def call(name,args=None):
 status,result=rpc('tools/call',{'name':name,'arguments':args or {}})
 if status!=200 or 'error' in result or result['result'].get('isError'):raise RuntimeError('tool_failed:'+name)
 return json.loads(result['result']['content'][0]['text'])
def request(url,secure=False):
 if secure:
  c=http.client.HTTPSConnection('127.0.0.1',19099,timeout=20,context=ssl.create_default_context(cafile=a.ca));c.set_tunnel('example.com',443);target=url
 else:c=http.client.HTTPConnection('127.0.0.1',19099,timeout=15);target=url
 c.request('GET',target,headers={'Connection':'close'});r=c.getresponse();status=r.status;data=r.read();c.close();return status,data
class Origin(http.server.BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  body=b'native-device-chain';self.send_response(200);self.send_header('Content-Length',str(len(body)));self.send_header('Content-Type','text/plain');self.end_headers();self.wfile.write(body)
server=http.server.ThreadingHTTPServer(('127.0.0.1',18081),Origin);threading.Thread(target=server.serve_forever,daemon=True).start();index=None;old_enabled=None
try:
 check(rpc('tools/list',auth=False)[0]==401,'MCP rejects missing credentials')
 status,initialized=rpc('initialize',{'protocolVersion':'2024-11-05','capabilities':{},'clientInfo':{'name':'P7 native probe','version':'1'}})
 check(status==200 and initialized['id']==1 and 'tools' in initialized['result']['capabilities'],'MCP initialization and numeric response identity')
 status,tools=rpc('tools/list');check(status==200 and len(tools['result']['tools'])==43 and all('inputSchema' in t for t in tools['result']['tools']),'MCP discovers all 43 schemas on the device')
 if not call('get_proxy_status')['running']:call('toggle_recording',{'enabled':True})
 check(call('get_proxy_status')['running'],'Native proxy and HarmonyOS VPN report running')
 hdc('rport','tcp:18081','tcp:18081')
 url='http://127.0.0.1:18081/p7-native-marker';status,body=request(url);check(status==200 and body==b'native-device-chain','Explicit HTTP crosses device proxy and reverse-forwarded real origin')
 tls_path='/?aquascope-native-p7='+str(time.time_ns());tls_url='https://example.com'+tls_path;status,body=request(tls_path,True);https_body=body;print('HTTPS response status='+str(status)+' bytes='+str(len(body)),flush=True);check(status==200 and bool(body),'HTTPS CONNECT uses retained CA and verifies public TLS upstream')
 old_enabled=call('list_rules')['mapLocal']['enabled'];call('remove_map_rule',{'enabled':True})
 index=call('create_map_local',{'name':'P7 temporary native probe','url':'http://p7-native.invalid/*','status_code':209,'body':'native-device-mapped'})['index']
 status,body=request('http://p7-native.invalid/probe');check(status==209 and body==b'native-device-mapped','MCP mutation updates the actual production interceptor chain')
 flows=call('list_flows')['records'];tls_flow=max((r for r in flows if r['url']==tls_url and r['status']==200),key=lambda row:row['recordId'],default=None);check(tls_flow is not None,'Verified HTTPS reaches the device capture index');tls_bytes=call('get_flow_body',{'recordId':tls_flow['recordId'],'direction':'response','length':65536});check(base64.b64decode(tls_bytes['base64'])==https_body,'Captured HTTPS bytes match the client response');mapped=next((r for r in flows if r['url']=='http://p7-native.invalid/probe'),None);check(mapped is not None and mapped['status']==209,'MCP reads the same live capture index')
 actual=call('get_flow_body',{'recordId':mapped['recordId'],'direction':'response'});check(base64.b64decode(actual['base64'])==b'native-device-mapped','MCP body bytes match the intercepted response')
 audit=hdc('shell','-b',bundle,'cat','data/storage/el2/base/files/mcp-audit.jsonl');check(token not in audit and 'get_proxy_status' in audit,'Device audit contains outcomes without bearer credential')
 histories=json.loads(hdc('shell','-b',bundle,'cat','data/storage/el2/base/files/histories.json'));check(bool(histories),'Captured device requests persist into native history')
except Exception as error:
 print('PROBE STOPPED: '+type(error).__name__+' '+(str(error) if isinstance(error,(AssertionError,RuntimeError)) else ''),flush=True)
 checks.append({'check':'probe_completed','passed':False,'error_type':type(error).__name__})
finally:
 if index is not None:
  try:call('remove_map_rule',{'index':index});check(True,'Temporary map rule removed')
  except Exception:checks.append({'check':'temporary_rule_cleanup','passed':False})
 if old_enabled is not None:
  try:call('remove_map_rule',{'enabled':old_enabled});check(True,'Original map enable state restored')
  except Exception:checks.append({'check':'original_map_state_restore','passed':False})
 server.shutdown();server.server_close()
 report={'device':a.device,'bundle':bundle,'timestamp':time.strftime('%Y-%m-%dT%H:%M:%S%z'),'checks':checks,'failed':sum(not row['passed'] for row in checks)}
 Path(a.out).write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
 raise SystemExit(bool(report['failed']))
