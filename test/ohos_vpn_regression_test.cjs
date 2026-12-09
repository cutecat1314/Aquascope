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
