// Run with: node --test test/ohos_vpn_test.cjs
const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick, deferred } = require('./support/ohos_runtime.cjs');

function decodedPackets(f) {
  return f.packets.map(bytes => {
    const reader = new f.packet.VpnByteReader(bytes);
    const ip = f.packet.IPPacketFactory.createIP4Header(reader);
    const tcp = f.packet.TCPPacketFactory.createTCPHeader(reader);
    return { ip, tcp, body: Buffer.from(reader.readBytes(reader.remaining())) };
  });
}

function receive(f, text) {
  const bytes = Uint8Array.from(Buffer.from(text));
  f.tcp.handlers.message({ message: bytes.buffer });
}

async function pendingConnect() {
  const f = fixture();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  f.tcp.send = async options => { f.sent.push(Buffer.from(options.data)); };
  f.send(100, '', 0x02);
  f.send(101, 'GET / HTTP/1.1\r\n\r\n');
  await tick();
  assert.equal(f.sent.length, 1);
  return f;
}

test('HarmonyOS buffers a fragmented CONNECT reply and strips its headers', async () => {
  const f = await pendingConnect();
  receive(f, 'HTTP/1.1 200 Connection');
  receive(f, ' established\r\nX-Test: value\r\n');
  await tick();
  assert.equal(f.sent.length, 1, 'client data must wait until CONNECT headers finish');
  receive(f, '\r\nupstream-body');
  await tick();
  assert.equal(f.sent[1].toString(), 'GET / HTTP/1.1\r\n\r\n');
  assert.equal(Buffer.concat(decodedPackets(f).map(packet => packet.body)).toString(), 'upstream-body');
});

for (const status of [403, 502]) {
  test(`HarmonyOS CONNECT ${status} resets the client without sending its payload`, async () => {
    const f = await pendingConnect();
    receive(f, `HTTP/1.1 ${status} Failed\r\nContent-Length: 0\r\n\r\n`);
    await tick();
    assert.equal(f.sent.length, 1);
    assert.equal(f.tunnel.sessions.size, 0);
    assert.equal(decodedPackets(f).at(-1).tcp.isRST(), true);
  });
}

test('HarmonyOS rejects an oversized CONNECT response header', async () => {
  const f = await pendingConnect();
  receive(f, 'HTTP/1.1 200 OK\r\nX-Large: ' + 'a'.repeat(16384));
  await tick();
  assert.equal(f.tunnel.sessions.size, 0);
  assert.equal(f.sent.length, 1);
  assert.equal(decodedPackets(f).at(-1).tcp.isRST(), true);
});

test('HarmonyOS keeps future TCP segments out of the stream until missing bytes are retransmitted', async () => {
  const f = fixture();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  f.send(100, '', 0x02);
  f.send(105, '/ HTTP/1.1\r\n\r\n');
  await tick();
  assert.equal(f.sent.length, 0, 'out-of-order bytes must not reach the upstream');
  assert.equal(decodedPackets(f).at(-1).tcp.ackNumber, 101);
  f.send(101, 'GET ');
  f.send(105, '/ HTTP/1.1\r\n\r\n');
  await tick();
  assert.equal(Buffer.concat(f.sent.slice(1)).toString(), 'GET / HTTP/1.1\r\n\r\n');
});

test('HarmonyOS acknowledges duplicate bytes with the current cumulative TCP sequence', async () => {
  const f = fixture();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  f.send(100, '', 0x02);
  f.send(101, 'GET ');
  await tick();
  f.send(101, 'G');
  await tick();
  assert.equal(decodedPackets(f).at(-1).tcp.ackNumber, 105);
  assert.equal(Buffer.concat(f.sent.slice(1)).toString(), 'GET ');
});

test('HarmonyOS retransmits the same SYN-ACK when the client retries SYN', async () => {
  const f = fixture();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  f.send(100, '', 0x02);
  await tick();
  f.send(100, '', 0x02);
  await tick();
  assert.equal(f.packets.length, 2);
  assert.deepEqual(f.packets[1], f.packets[0]);
  assert.equal(decodedPackets(f)[1].tcp.isSYN(), true);
});

test('HarmonyOS pure ACK cannot skip missing client payload bytes', async () => {
  const f = fixture();
  f.tunnel.running = true;
  f.tunnel.tunFd = 10;
  f.send(100, '', 0x02);
  await tick();
  const serverAck = (decodedPackets(f)[0].tcp.sequenceNumber + 1) >>> 0;
  f.send(150, '', 0x10, serverAck);
  f.send(101, 'GET / HTTP/1.1\r\n\r\n', 0x10, serverAck);
  await tick();
  assert.equal(Buffer.concat(f.sent.slice(1)).toString(), 'GET / HTTP/1.1\r\n\r\n');
});

test('HarmonyOS forwards TCP payload without waiting for PSH', async () => {
  const f = fixture();
  f.tunnel.running = true;
  f.send(100, '', 0x02);
  f.send(101, 'GET / HTTP/1.1\r\nHost: example.com\r\n\r\n');
  await tick();
  assert.match(f.sent[0].toString(), /^CONNECT 1\.1\.1\.1:80 HTTP\/1\.1/);
  assert.equal(Buffer.concat(f.sent.slice(1)).toString(), 'GET / HTTP/1.1\r\nHost: example.com\r\n\r\n');
});

test('HarmonyOS serializes socket sends while more TCP packets arrive', async () => {
  const f = fixture();
  f.tunnel.running = true;
  const firstSend = deferred();
  const originalSend = f.tcp.send.bind(f.tcp);
  let dataSends = 0;
  f.tcp.send = options => {
    if (Buffer.from(options.data).toString().startsWith('CONNECT ')) return originalSend(options);
    f.sent.push(Buffer.from(options.data));
    return ++dataSends === 1 ? firstSend.promise : Promise.resolve();
  };
  f.send(100, '', 0x02);
  f.send(101, 'GET ', 0x18);
  await tick();
  f.send(105, '/ HTTP/1.1\r\n\r\n', 0x18);
  assert.equal(dataSends, 1, 'second send must wait for the first');
  firstSend.resolve();
  await tick();
  assert.equal(Buffer.concat(f.sent.slice(1)).toString(), 'GET / HTTP/1.1\r\n\r\n');
});

test('HarmonyOS stopping during VPN creation does not restart the tunnel', async () => {
  const f = fixture();
  const creating = deferred();
  f.connection.create = () => creating.promise;
  const starting = f.tunnel.start();
  await tick();
  f.tunnel.stop();
  creating.resolve(10);
  await starting;
  assert.equal(f.state.running, false);
  assert.equal(f.counters.reads, 0);
  assert.ok(f.counters.destroyed >= 2, 'late-created VPN must be destroyed');
});

test('HarmonyOS TUN read failure clears state and releases the VPN', async () => {
  const f = fixture();
  f.fileIo.read = async () => { throw new Error('TUN disconnected'); };
  await f.tunnel.start();
  await tick();
  assert.equal(f.state.running, false);
  assert.equal(f.tunnel.tunFd, -1);
  assert.ok(f.counters.destroyed >= 2);
});

test('HarmonyOS non-blocking TUN EAGAIN retries without stopping capture', async () => {
  const f = fixture();
  let reads = 0;
  const pending = deferred();
  f.fileIo.read = () => {
    if (++reads === 1) return Promise.reject({ code: 13900010, message: 'Try again' });
    return pending.promise;
  };
  await f.tunnel.start();
  await new Promise(resolve => setTimeout(resolve, 25));
  assert.ok(reads >= 2);
  assert.equal(f.state.running, true);
  f.tunnel.stop();
  pending.resolve(0);
});
