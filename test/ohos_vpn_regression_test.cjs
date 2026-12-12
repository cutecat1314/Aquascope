const assert = require('node:assert/strict');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { fixture, tick, deferred } = require('./support/ohos_runtime.cjs');

test('late TCP connect completion cannot remove a replacement connection with the same tuple', async () => {
  const f = fixture();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  const connecting = deferred();
  f.tcp.connect = () => connecting.promise;
  f.send(100, '', 2);
  f.send(101, 'GET / HTTP/1.1\r\n\r\n');
  const old = [...f.tunnel.sessions.values()][0];
  f.send(200, '', 2);
  const current = [...f.tunnel.sessions.values()][0];
  assert.notEqual(current, old);
  connecting.resolve();
  await tick();
  assert.equal(f.tunnel.sessions.get(current.key), current);
});

test('queued TCP message after close cannot inject data into a reused connection', async () => {
  const f = fixture();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  f.send(100, '', 2);
  f.send(101, 'GET / HTTP/1.1\r\n\r\n');
  await tick();
  const message = f.tcp.handlers.message;
  f.send(200, '', 2);
  await tick();
  const count = f.packets.length;
  message({ message: Uint8Array.from(Buffer.from('stale-body')).buffer });
  await tick();
  assert.equal(f.packets.length, count);
});

test('failed CONNECT send from a retired socket cannot reset the replacement TCP connection', async () => {
  const f = fixture();
  const sending = deferred();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  f.tcp.send = () => sending.promise;
  f.send(100, '', 2);
  f.send(101, 'GET / HTTP/1.1\r\n\r\n');
  await tick();
  f.send(200, '', 2);
  await tick();
  const current = [...f.tunnel.sessions.values()][0];
  const count = f.packets.length;
  // deferred exposes only resolve; a rejected adopted promise simulates a late failure.
  sending.resolve(Promise.reject(new Error('old socket closed')));
  await tick();
  assert.equal(f.tunnel.sessions.get(current.key), current);
  assert.equal(f.packets.length, count);
});

function tcpPacket(f, payload = '') {
  const ip = new f.packet.IP4Header();
  Object.assign(ip, { internetHeaderLength: 5, protocol: 6, sourceIP: 0x0a000002,
    destinationIP: 0x01010101, totalLength: 40 + payload.length });
  const tcp = new f.packet.TCPHeader();
  Object.assign(tcp, { sourcePort: 12345, destinationPort: 80, sequenceNumber: 100,
    dataOffset: 5, flags: 2 });
  return f.packet.TCPPacketFactory.createPacketData(ip, tcp, Buffer.from(payload));
}

test('IPv4 parser rejects truncated packets and invalid header lengths', () => {
  const f = fixture();
  for (const mutate of [b => { b[0] = 0x44; }, b => { b[0] = 0x4f; },
    b => { b[2] = 0; b[3] = 19; }, b => { b[2] = 1; b[3] = 0; }]) {
    const bytes = tcpPacket(f);
    mutate(bytes);
    assert.equal(f.packet.IPPacketFactory.createIP4Header(new f.packet.VpnByteReader(bytes)), null);
  }
});

test('IPv4 total length excludes trailing bytes from the TCP payload', () => {
  const f = fixture();
  const bytes = Buffer.concat([tcpPacket(f, 'hello'), Buffer.from('padding')]);
  const reader = new f.packet.VpnByteReader(bytes);
  assert.ok(f.packet.IPPacketFactory.createIP4Header(reader));
  assert.ok(f.packet.TCPPacketFactory.createTCPHeader(reader));
  assert.equal(Buffer.from(reader.readBytes(reader.remaining())).toString(), 'hello');
});

test('invalid TCP data offset cannot establish a session', () => {
  const f = fixture();
  const bytes = tcpPacket(f);
  bytes[32] = 0x40;
  f.tunnel.handlePacket(bytes);
  assert.equal(f.tunnel.sessions.size, 0);
});

test('IPv4 fragments are not interpreted as standalone TCP headers', () => {
  const f = fixture();
  for (const flag of [0x2000, 1]) {
    const bytes = tcpPacket(f);
    bytes[6] = flag >>> 8; bytes[7] = flag & 255;
    f.tunnel.handlePacket(bytes);
  }
  assert.equal(f.tunnel.sessions.size, 0);
});

test('UDP parser validates its declared size and ignores trailing padding', () => {
  const f = fixture();
  for (const length of [0, 7, 12]) {
    const bytes = Uint8Array.from([0, 1, 0, 53, 0, length, 0, 0, 65, 66]);
    assert.equal(f.packet.UDPPacketFactory.createUDPHeader(new f.packet.VpnByteReader(bytes)), null);
  }
  const reader = new f.packet.VpnByteReader(Uint8Array.from([0, 1, 0, 53, 0, 9, 0, 0, 65, 66]));
  assert.ok(f.packet.UDPPacketFactory.createUDPHeader(reader));
  assert.deepEqual([...reader.readBytes(reader.remaining())], [65]);
});

test('TCP parser accepts every truncated prefix without throwing or inventing a header', () => {
  const f = fixture();
  const bytes = tcpPacket(f, 'payload');
  for (let cut = 0; cut < 20; cut += 1) {
    const truncated = bytes.subarray(20, 20 + cut);
    let header = null;
    assert.doesNotThrow(() => {
      header = f.packet.TCPPacketFactory.createTCPHeader(new f.packet.VpnByteReader(truncated));
    });
    assert.equal(header, null, `truncated TCP header at ${cut} bytes`);
  }
});

test('UDP declared length larger than the datagram is rejected', () => {
  const f = fixture();
  for (const length of [10, 11, 65535]) {
    const bytes = Uint8Array.from([0, 1, 0, 53, 0, length, 0, 0, 65]);
    assert.equal(f.packet.UDPPacketFactory.createUDPHeader(new f.packet.VpnByteReader(bytes)), null);
  }
});

test('empty UDP datagrams preserve packet boundaries in the relay queue', () => {
  const f = fixture();
  const { VpnSession, VpnProtocol } = f.load('VpnSession');
  const session = new VpnSession(VpnProtocol.UDP, 1, 1, 2, 2);
  session.queueDatagram(new Uint8Array(0));
  session.queueDatagram(Uint8Array.of(42));
  assert.deepEqual(session.shiftDatagram(), new Uint8Array(0));
  assert.deepEqual(session.shiftDatagram(), Uint8Array.of(42));
});

test('zero-length unknown TCP option cannot hang the VPN parser', () => {
  const script = `
    const assert = require('node:assert/strict');
    const { fixture } = require(${JSON.stringify(require.resolve('./support/ohos_runtime.cjs'))});
    const f = fixture();
    const bytes = Uint8Array.from([0,1,0,80,0,0,0,1,0,0,0,0,0x60,2,0,0,0,0,0,0,30,0,0,0]);
    assert.equal(f.packet.TCPPacketFactory.createTCPHeader(new f.packet.VpnByteReader(bytes)), null);
  `;
  const result = spawnSync(process.execPath, ['-e', script], { timeout: 5000, encoding: 'utf8' });
  assert.equal(result.error, undefined, 'parser must complete within the timeout');
  assert.equal(result.status, 0, result.stderr);
});

test('TCP options validate lengths, skip extensions, and stop at END before padding', () => {
  const f = fixture();
  function parse(options) {
    const bytes = new Uint8Array(20 + options.length);
    bytes[12] = ((20 + options.length) / 4) << 4;
    bytes.set(options, 20);
    return f.packet.TCPPacketFactory.createTCPHeader(new f.packet.VpnByteReader(bytes));
  }
  for (const options of [[2,2,1,1], [3,4,7,0], [4,3,0,0], [8,2,0,0], [30,8,0,0]]) {
    assert.equal(parse(options), null);
  }
  const header = parse([30,4,9,9,2,4,5,180,0,2,4,0]);
  assert.ok(header);
  assert.equal(header.maxSegmentSize, 1460);
  assert.ok(parse([0,30,0,0]), 'bytes after END are not parsed as options');
});

function v6Packet(next, payload, declaredLength) {
  const bytes = new Uint8Array(40 + payload.length);
  bytes[0] = 0x60;
  const length = declaredLength === undefined ? payload.length : declaredLength;
  bytes[4] = (length >>> 8) & 0xff;
  bytes[5] = length & 0xff;
  bytes[6] = next;
  bytes[7] = 64;
  for (let i = 0; i < 16; i += 1) {
    bytes[8 + i] = i + 1;
    bytes[24 + i] = 0xf0 + i;
  }
  bytes.set(payload, 40);
  return bytes;
}

test('IPv6 extension chains validate bounds and never become TCP headers', () => {
  const f = fixture();
  const icmp = f.packet.ICMPPacketFactory;
  const hbh = Uint8Array.from([59, 0, 0, 0, 0, 0, 0, 0]);
  const routing = Uint8Array.from([59, 0, 0, 0, 0, 0, 0, 0]);
  const dest = Uint8Array.from([6, 0, 0, 0, 0, 0, 0, 0]);
  const fragment = Uint8Array.from([59, 0, 0, 0, 0, 0, 0, 0]);
  const ah = Uint8Array.from([59, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  assert.equal(icmp.v6ChainStatus(v6Packet(0, hbh)), 0, 'hop-by-hop');
  assert.equal(icmp.v6ChainStatus(v6Packet(43, routing)), 0, 'routing');
  assert.equal(icmp.v6ChainStatus(v6Packet(60, dest)), 0, 'destination');
  assert.equal(icmp.v6ChainStatus(v6Packet(44, fragment)), 0, 'fragment header');
  assert.equal(icmp.v6ChainStatus(v6Packet(51, ah)), 0, 'authentication header');
  assert.equal(icmp.v6ChainStatus(v6Packet(59, new Uint8Array(0))), 0, 'no next header');
  assert.equal(icmp.v6ChainStatus(v6Packet(50, new Uint8Array(24))), 0, 'ESP stops before opaque payload');

  const chain = new Uint8Array(hbh.length + routing.length + dest.length);
  chain.set([43, 0, 0, 0, 0, 0, 0, 0], 0);
  chain.set([60, 0, 0, 0, 0, 0, 0, 0], 8);
  chain.set(dest, 16);
  assert.equal(icmp.v6ChainStatus(v6Packet(0, chain)), 0, 'nested chain');

  for (const bytes of [
    new Uint8Array(0),
    v6Packet(6, new Uint8Array(0)).slice(0, 39),
    v6Packet(6, new Uint8Array(0), 1),
    v6Packet(0, new Uint8Array([59])),
    v6Packet(0, new Uint8Array([59, 0, 0, 0, 0, 0, 0])),
    v6Packet(44, new Uint8Array([59, 0, 0, 0, 0, 0, 0])),
    v6Packet(51, new Uint8Array([59, 1, 0, 0])),
    v6Packet(43, Uint8Array.from([59, 255, 0, 0, 0, 0, 0, 0])),
    v6Packet(44, Uint8Array.from([59, 0, 0, 2, 0, 0, 0, 0])),
  ]) {
    assert.equal(icmp.v6ChainStatus(bytes), 1, 'malformed/truncated chain rejected');
    assert.equal(icmp.createV6Unreachable(bytes), null,
      'malformed packet does not generate an ICMPv6 reply');
  }

  const deep = new Uint8Array(17 * 8);
  for (let i = 0; i < 17; i += 1) {
    deep[i * 8] = i === 16 ? 59 : 0;
    deep[i * 8 + 1] = 0;
  }
  assert.equal(icmp.v6ChainStatus(v6Packet(0, deep)), 1, 'chain depth bounded');
});

test('IPv6 fragments are counted and dropped without reassembly or a reply', () => {
  const f = fixture();
  const icmp = f.packet.ICMPPacketFactory;
  const base = [59, 0, 0, 0, 0, 0, 0, 0];
  for (const flags of [0x0001, 0x0008, 0x1238]) {
    const fragment = Uint8Array.from(base);
    fragment[2] = (flags >>> 8) & 0xff;
    fragment[3] = flags & 0xff;
    const packet = v6Packet(44, fragment);
    assert.equal(icmp.isV6Fragment(packet), true);
    const before = f.packets.length;
    assert.doesNotThrow(() => f.tunnel.handlePacket(packet));
    assert.equal(f.packets.length, before, 'fragment produces no packet or session');
  }
  const whole = v6Packet(59, new Uint8Array(0));
  assert.equal(icmp.isV6Fragment(whole), false);
  const reply = icmp.createV6Unreachable(whole);
  assert.ok(reply && (reply[0] >>> 4) === 6, 'valid unsupported v6 packet can be rejected');
});

function clientHello(host, options = {}) {
  const hostBytes = Buffer.from(host, 'ascii');
  const sniName = Buffer.alloc(3 + hostBytes.length);
  sniName[0] = 0;
  sniName.writeUInt16BE(hostBytes.length, 1);
  hostBytes.copy(sniName, 3);
  const list = Buffer.alloc(2 + sniName.length);
  list.writeUInt16BE(sniName.length + (options.listDelta || 0), 0);
  sniName.copy(list, 2);
  const extension = Buffer.alloc(4 + list.length);
  extension.writeUInt16BE(0, 0);
  extension.writeUInt16BE(list.length + (options.extensionDelta || 0), 2);
  list.copy(extension, 4);
  const extensionsLength = Buffer.alloc(2);
  extensionsLength.writeUInt16BE(extension.length, 0);
  const body = Buffer.concat([
    Buffer.from([0x03, 0x03]), Buffer.alloc(32, 7),
    Buffer.from([0]), Buffer.from([0, 2, 0x13, 0x01]),
    Buffer.from([1, 0]), extensionsLength, extension,
  ]);
  if (options.invalidHost) {
    const at = body.indexOf(hostBytes);
    if (at >= 0) body[at] = 0x01;
  }
  const handshake = Buffer.alloc(4 + body.length);
  handshake[0] = 1;
  handshake[1] = (body.length >>> 16) & 0xff;
  handshake[2] = (body.length >>> 8) & 0xff;
  handshake[3] = body.length & 0xff;
  body.copy(handshake, 4);
  const record = Buffer.alloc(5 + handshake.length);
  record[0] = 0x16;
  record[1] = 0x03;
  record[2] = 0x01;
  record.writeUInt16BE(handshake.length, 3);
  handshake.copy(record, 5);
  return record;
}

test('TLS ClientHello SNI parser accepts valid host and rejects malformed records', () => {
  const f = fixture();
  const { VpnHost } = f.load('VpnHost');
  const valid = clientHello('api.example.test');
  assert.equal(VpnHost.read(valid).host, 'api.example.test');
  assert.equal(VpnHost.read(clientHello('')).host, '');
  assert.equal(VpnHost.read(clientHello('bad', { invalidHost: true })).host, '');
  assert.equal(VpnHost.read(clientHello('bad', { listDelta: 1 })).host, '');
  assert.equal(VpnHost.read(clientHello('bad', { extensionDelta: 1 })).host, '');

  for (let cut = 0; cut < valid.length; cut += 1) {
    const prefix = valid.subarray(0, cut);
    let result = null;
    assert.doesNotThrow(() => { result = VpnHost.read(prefix); },
      `ClientHello prefix ${cut} must not throw`);
    assert.equal(result.host, '', `incomplete ClientHello ${cut} has no host`);
  }
  const badVersion = Buffer.from(valid);
  badVersion[1] = 0x02;
  assert.equal(VpnHost.read(badVersion).host, '');
  const zeroLength = Buffer.from(valid);
  zeroLength.writeUInt16BE(0, 3);
  assert.equal(VpnHost.read(zeroLength).host, '');
  const oversizedRecord = Buffer.from(valid);
  oversizedRecord.writeUInt16BE(16385, 3);
  assert.equal(VpnHost.read(oversizedRecord).host, '');
  const declaredBeyondInput = Buffer.from(valid);
  declaredBeyondInput.writeUInt16BE(valid.length, 3);
  const pending = VpnHost.read(declaredBeyondInput);
  assert.equal(pending.host, '');
  assert.equal(pending.incomplete, true);
});
