const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick } = require('./support/ohos_runtime.cjs');

function u16(n) { return Buffer.from([n >> 8, n & 255]); }
function clientHello(host) {
  const name = Buffer.from(host);
  const names = Buffer.concat([Buffer.from([0]), u16(name.length), name]);
  const extension = Buffer.concat([u16(0), u16(names.length + 2), u16(names.length), names]);
  const body = Buffer.concat([Buffer.from([3, 3]), Buffer.alloc(32), Buffer.from([0]),
    u16(2), Buffer.from([0x13, 1, 1, 0]), u16(extension.length), extension]);
  return Buffer.concat([Buffer.from([1, 0, body.length >> 8, body.length & 255]), body]);
}
function record(data) { return Buffer.concat([Buffer.from([22, 3, 1]), u16(data.length), data]); }
function setup(rules) {
  const f = fixture();
  f.tunnel.params.proxyPassDomains = rules;
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  const connects = [];
  f.tcp.connect = async options => { connects.push(options.address); };
  f.send(100, '', 0x02);
  return { ...f, connects };
}

test('HarmonyOS HTTP domain bypass waits for split Host headers and forwards directly', async () => {
  const f = setup(['*.example.com']);
  const first = 'GET / HTTP/1.1\r\nHo';
  f.send(101, first);
  await tick();
  assert.equal(f.connects.length, 0);
  const last = 'st: API.Example.COM.:8080\r\n\r\n';
  f.send(101 + first.length, last);
  await tick();
  assert.equal(f.connects[0].address, '1.1.1.1');
  assert.equal(Buffer.concat(f.sent).toString(), first + last);
});

test('HarmonyOS nonmatching domains still capture through CONNECT with the original destination', async () => {
  const f = setup(['*.example.com']);
  f.send(101, 'GET / HTTP/1.1\r\nHost: unrelated.test\r\n\r\n');
  await tick();
  assert.equal(f.connects[0].address, '127.0.0.1');
  assert.match(f.sent[0].toString(), /^CONNECT 1.1.1.1:80 /);
});

test('HarmonyOS reads TLS SNI spanning IP segments and multiple handshake records before bypassing', async () => {
  const f = setup(['api.example.com']);
  const hello = clientHello('API.EXAMPLE.COM');
  const first = record(hello.subarray(0, 43));
  const last = record(hello.subarray(43));
  f.send(101, first);
  await tick();
  assert.equal(f.connects.length, 0);
  f.send(101 + first.length, last.subarray(0, 2));
  await tick();
  assert.equal(f.connects.length, 0);
  f.send(103 + first.length, last.subarray(2));
  await tick();
  assert.equal(f.connects[0].address, '1.1.1.1');
  assert.deepEqual(Buffer.concat(f.sent), Buffer.concat([first, last]));
});

test('HarmonyOS domain parsing is bounded and malformed TLS cannot create a bypass', () => {
  const { VpnHost } = fixture().load('VpnHost');
  assert.equal(VpnHost.read(Buffer.alloc(65536, 65)).incomplete, false);
  const malformed = record(Buffer.from([1, 255, 255, 255]));
  assert.equal(VpnHost.read(malformed).host, '');
  assert.equal(VpnHost.read(malformed).incomplete, false);
  const valid = record(clientHello('example.com'));
  for (let size = 0; size < valid.length; size++) {
    const result = VpnHost.read(valid.subarray(0, size));
    assert.equal(result.host, '');
    assert.equal(result.incomplete, true);
  }
});

test('HarmonyOS bypass preserves IP, CIDR, literal rules and wildcard boundaries', () => {
  const f = setup(['192.168.0.0/16', '127.*', '*.example.com', '*safe+[x].test', 'LOCALHOST']);
  const matches = value => f.tunnel.shouldBypassProxy(value);
  assert.equal(matches('192.168.42.1'), true);
  assert.equal(matches('192.169.0.1'), false);
  assert.equal(matches('127.0.0.1'), true);
  assert.equal(matches('api.example.com'), true);
  assert.equal(matches('example.com'), false);
  assert.equal(matches('evil-example.com'), false);
  assert.equal(matches('foosafe+[x].test'), true);
  assert.equal(matches('foosafeeex.test'), false);
  assert.equal(f.tunnel.matchesCidr('1.1.1.1', '0.0.0.0/0.5'), false);
  assert.equal(f.tunnel.matchesCidr('1..1.1', '0.0.0.0/0'), false);
});

test('HarmonyOS supports absolute-form Host fallback and bracketed IPv6 without misparsing ports', () => {
  const { VpnHost } = fixture().load('VpnHost');
  assert.equal(VpnHost.read(Buffer.from('GET http://Example.com:80/path HTTP/1.0\r\n\r\n')).host, 'example.com');
  assert.equal(VpnHost.read(Buffer.from('GET http://Example.com?query=yes HTTP/1.0\r\n\r\n')).host, 'example.com');
  assert.equal(VpnHost.read(Buffer.from('GET / HTTP/1.1\r\nHost: [::1]:8080\r\n\r\n')).host, '::1');
  assert.equal(VpnHost.read(Buffer.from('PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n')).incomplete, false);
});
