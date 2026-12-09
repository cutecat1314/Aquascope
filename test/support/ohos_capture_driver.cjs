// Runs the actual HarmonyOS VPN implementation against real TCP sockets.
// Only the device Socket/TUN APIs are adapted to Node; no proxy logic is mocked.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const net = require('node:net');
const tls = require('node:tls');
const dgram = require('node:dgram');
const { Duplex, EventEmitter } = require('node:stream');
const { fixture } = require('./ohos_runtime.cjs');

const options = JSON.parse(process.argv[2]);
const f = fixture();
const clients = new Map();
const sockets = new Set();
let nextPort = 20000;
let packetCount = 0;
const datagrams = [];
let finishUdp;

class NativeSocket extends EventEmitter {
  connect(options) {
    this.socket = net.createConnection({ host: options.address.address, port: options.address.port });
    sockets.add(this.socket);
    this.socket.on('data', data => this.emit('message', {
      message: data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength),
    }));
    this.socket.on('close', () => this.emit('close'));
    this.socket.on('error', error => this.emit('error', error));
    return new Promise((resolve, reject) => {
      this.socket.once('connect', resolve);
      this.socket.once('error', reject);
    });
  }
  send(options) {
    return new Promise((resolve, reject) => this.socket.write(Buffer.from(options.data), error => {
      if (error) reject(error); else resolve();
    }));
  }
  off(event) { this.removeAllListeners(event); }
  async close() { this.socket?.destroy(); }
}
f.stubs['@kit.NetworkKit'].socket.constructTCPSocketInstance = () => new NativeSocket();
class NativeDatagram extends EventEmitter {
  constructor() {
    super();
    this.socket = dgram.createSocket('udp4');
    this.socket.on('message', data => this.emit('message', {
      message: data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength),
    }));
    this.socket.on('error', error => this.emit('error', error));
    this.socket.on('close', () => this.emit('close'));
  }
  bind(address) {
    return new Promise(resolve => this.socket.bind(address.port, address.address, resolve));
  }
  send(options) {
    return new Promise((resolve, reject) => this.socket.send(Buffer.from(options.data),
      options.address.port, options.address.address, error => error ? reject(error) : resolve()));
  }
  off(event) { this.removeAllListeners(event); }
  async close() { this.socket.close(); }
}
f.stubs['@kit.NetworkKit'].socket.constructUDPSocketInstance = () => new NativeDatagram();
f.tunnel.params.proxyPort = options.proxyPort;
f.tunnel.params.proxyPassDomains = options.passDomains || [];
f.tunnel.running = true;
f.tunnel.tunFd = 10;

class TunClient extends Duplex {
  constructor(port) {
    super();
    this.port = port;
    this.sourcePort = nextPort++;
    this.sequence = 100;
    this.ack = 0;
    clients.set(this.sourcePort, this);
    this.packet(Buffer.alloc(0), 0x02);
    this.sequence++;
  }
  _read() {}
  _write(data, _encoding, callback) {
    // Segment independently of HTTP/TLS boundaries and omit PSH deliberately.
    const size = options.fragmentFirst ? 2 : 800;
    for (let offset = 0; offset < data.length; offset += size) {
      const chunk = data.subarray(offset, offset + size);
      this.packet(chunk, 0x10);
      this.sequence += chunk.length;
    }
    callback();
  }
  packet(data, flags) {
    const ip = new f.packet.IP4Header();
    Object.assign(ip, { internetHeaderLength: 5, protocol: 6, sourceIP: 0x0a000002,
      destinationIP: 0x7f000001, timeToLive: 64, totalLength: 40 + data.length });
    const tcp = new f.packet.TCPHeader();
    Object.assign(tcp, { sourcePort: this.sourcePort, destinationPort: this.port,
      sequenceNumber: this.sequence, ackNumber: this.ack, dataOffset: 5, flags, windowSize: 65535 });
    f.tunnel.handlePacket(f.packet.TCPPacketFactory.createPacketData(ip, tcp, data));
  }
}
f.fileIo.write = async (_fd, buffer) => {
  packetCount++;
  const bytes = new Uint8Array(buffer);
  const reader = new f.packet.VpnByteReader(bytes);
  const ip = f.packet.IPPacketFactory.createIP4Header(reader);
  assert.equal(f.packet.PacketUtil.calculateChecksum(bytes, 0, ip.getIPHeaderLength()), 0);
  if (ip.protocol === 17) {
    const udp = f.packet.UDPPacketFactory.createUDPHeader(reader);
    assert.equal(udp.length, reader.remaining() + 8);
    datagrams.push(Buffer.from(reader.readBytes(reader.remaining())).toString('base64'));
    if (datagrams.length === 2) finishUdp({ datagrams, packetCount });
    return bytes.length;
  }
  const tcp = f.packet.TCPPacketFactory.createTCPHeader(reader);
  assert.equal(f.packet.PacketUtil.calculateTCPHeaderChecksum(bytes, ip.getIPHeaderLength(),
    bytes.length - ip.getIPHeaderLength(), ip.destinationIP, ip.sourceIP), 0);
  const client = clients.get(tcp.destinationPort);
  if (!client || client.destroyed) return bytes.length;
  if (tcp.isSYN()) {
    client.ack = (tcp.sequenceNumber + 1) >>> 0;
    queueMicrotask(() => client.packet(Buffer.alloc(0), 0x10));
  } else if (reader.remaining() > 0) {
    assert.equal(tcp.sequenceNumber, client.ack, 'TUN response sequence must stay contiguous');
    const body = Buffer.from(reader.readBytes(reader.remaining()));
    client.ack = (client.ack + body.length) >>> 0;
    client.push(body);
    queueMicrotask(() => client.packet(Buffer.alloc(0), 0x10));
  } else if (tcp.isFIN()) {
    client.push(null);
  } else if (tcp.isRST()) {
    client.destroy(new Error('VPN returned TCP reset'));
  }
  return bytes.length;
};

function clientStream() {
  const raw = new TunClient(options.targetPort);
  return options.secure ? tls.connect({ socket: raw,
    ...(options.sni ? { servername: options.serverName || 'localhost' } : {}),
    // Browsers negotiate HTTP/2 through ALPN; without this the handshake falls
    // back to HTTP/1.1 and the h2 termination path is never exercised.
    ...(options.alpn ? { ALPNProtocols: options.alpn } : {}),
    ca: options.trust === false ? [] : fs.readFileSync(options.caPath), rejectUnauthorized: true,
    checkServerIdentity: (_host, cert) => tls.checkServerIdentity(options.sni ? options.serverName || 'localhost' : '127.0.0.1', cert),
  }) : raw;
}

async function request(index) {
  const stream = clientStream();
  return new Promise((resolve, reject) => {
    const chunks = [];
    let finished = false;
    const timer = setTimeout(() => { stream.destroy(); reject(new Error('capture chain timed out')); }, 7000);
    const finish = () => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      resolve({ index, response: Buffer.concat(chunks).toString('base64'), authorized: stream.authorized });
      stream.destroy();
    };
    stream.on('data', chunk => {
      chunks.push(chunk);
      // SSE is intentionally a long-lived connection. Complete the test once
      // both streamed events have arrived, without waiting for socket EOF.
      if (options.path === '/events' && Buffer.concat(chunks).includes(Buffer.from('data: 鸿蒙事件\n\n'))) finish();
    });
    stream.on('error', error => { clearTimeout(timer); reject(error); });
    stream.on('end', finish);
    const send = () => {
      const body = Buffer.from(options.body || '');
      const headers = `${body.length ? 'POST' : 'GET'} ${options.path || '/plain'}?index=${index} HTTP/1.1\r\n`
        + `Host: ${options.httpHost || '127.0.0.1'}${options.omitHostPort ? '' : ':' + options.targetPort}\r\nConnection: close\r\n`
        + `Content-Type: text/plain; charset=utf-8\r\nContent-Length: ${body.length}\r\n\r\n`;
      stream.write(Buffer.concat([Buffer.from(headers), body]));
    };
    if (options.secure) stream.once('secureConnect', send); else send();
  });
}

function requestHttp2() {
  const http2 = require('node:http2');
  const stream = clientStream();
  const scheme = options.secure ? 'https' : 'http';
  const session = http2.connect(`${scheme}://127.0.0.1:${options.targetPort}`, { createConnection: () => stream });
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => fail(new Error('HTTP/2 capture timed out')), 7000);
    function fail(error) { clearTimeout(timer); session.destroy(); stream.destroy(); reject(error); }
    session.on('error', fail);
    Promise.all(Array.from({ length: options.count || 1 }, (_, index) => new Promise((done, failed) => {
      const request = session.request({ ':method': 'GET', ':path': `${options.path || '/h2'}?index=${index}` });
      const chunks = [];
      let status;
      request.on('response', headers => { status = headers[':status']; });
      request.on('data', chunk => chunks.push(chunk));
      request.on('error', failed);
      request.on('end', () => done({ index, status, response: Buffer.concat(chunks).toString('base64') }));
      request.end();
    }))).then(responses => {
      clearTimeout(timer); session.destroy(); stream.destroy(); resolve({ responses, packetCount });
    }, fail);
  });
}

async function http2Exchange() {
  // A caller supplied target lets the test own a TLS origin with ALPN h2; the
  // fallback keeps the h2c prior knowledge case self-contained.
  if (options.targetPort) return requestHttp2();
  const origin = require('node:http2').createServer();
  origin.on('stream', (stream, headers) => {
    stream.respond({ ':status': 200, 'content-type': 'text/plain; charset=utf-8' });
    stream.end(`ohos-chain:${headers[':path'].split('?')[0]}:`);
  });
  await new Promise(resolve => origin.listen(0, '127.0.0.1', resolve));
  options.targetPort = origin.address().port;
  try { return await requestHttp2(); } finally { origin.close(); }
}

function requestWebSocket() {
  const stream = clientStream();
  const key = Buffer.from('aquascope-ohos-ws!').toString('base64');
  const expectedAccept = require('node:crypto').createHash('sha1')
    .update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
  return new Promise((resolve, reject) => {
    let buffer = Buffer.alloc(0);
    let headers;
    const frames = [];
    const timer = setTimeout(() => fail(new Error('WebSocket capture timed out')), 7000);
    function fail(error) { clearTimeout(timer); stream.destroy(); reject(error); }
    function sendFrame(opcode, payload) {
      assert.ok(payload.length < 126);
      const mask = Buffer.from([1, 2, 3, 4]);
      const masked = Buffer.from(payload.map((byte, index) => byte ^ mask[index % 4]));
      stream.write(Buffer.concat([Buffer.from([0x80 | opcode, 0x80 | payload.length]), mask, masked]));
    }
    stream.on('error', fail);
    stream.on('data', bytes => {
      try {
        buffer = Buffer.concat([buffer, bytes]);
        if (!headers) {
          const end = buffer.indexOf('\r\n\r\n');
          if (end < 0) return;
          headers = buffer.subarray(0, end).toString(); buffer = buffer.subarray(end + 4);
          assert.match(headers, /^HTTP\/1.1 101/);
          assert.ok(headers.includes(expectedAccept));
          sendFrame(1, Buffer.from('鸿蒙 WebSocket'));
          sendFrame(2, Buffer.from([0, 128, 255]));
        }
        while (buffer.length >= 2) {
          const opcode = buffer[0] & 15;
          const length = buffer[1] & 127;
          assert.ok(length < 126 && !(buffer[1] & 128));
          if (buffer.length < 2 + length) return;
          const payload = buffer.subarray(2, 2 + length); buffer = buffer.subarray(2 + length);
          if (opcode === 1 || opcode === 2) frames.push({ opcode, data: payload.toString('base64') });
          if (frames.length === 2) {
            clearTimeout(timer); sendFrame(8, Buffer.from([3, 232])); stream.destroy();
            resolve({ frames, packetCount, authorized: stream.authorized });
            return;
          }
        }
      } catch (error) { fail(error); }
    });
    const send = () => stream.write(`GET /websocket HTTP/1.1\r\nHost: 127.0.0.1:${options.targetPort}\r\n`
      + `Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ${key}\r\n\r\n`);
    if (options.secure) stream.once('secureConnect', send); else send();
  });
}

function udpExchange() {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`DNS relay timed out (${datagrams.length} replies)`)), 5000);
    finishUdp = value => { clearTimeout(timer); resolve(value); };
    for (let index = 0; index < 2; index++) {
      const query = Buffer.from('123401000001000000000000076578616d706c6503636f6d0000010001', 'hex');
      query.writeUInt16BE(0x1234 + index);
      const ip = new f.packet.IP4Header();
      Object.assign(ip, { internetHeaderLength: 5, protocol: 17, sourceIP: 0x0a000002,
        destinationIP: 0x7f000001, timeToLive: 64, totalLength: 28 + query.length });
      const udp = Buffer.alloc(8);
      udp.writeUInt16BE(12345, 0);
      udp.writeUInt16BE(options.targetPort, 2);
      udp.writeUInt16BE(8 + query.length, 4);
      f.tunnel.handlePacket(new Uint8Array(Buffer.concat([Buffer.from(ip.toBytes()), udp, query])));
    }
  });
}

const work = options.udp ? udpExchange() : options.http2 ? http2Exchange() : options.websocket ? requestWebSocket() :
  Promise.all(Array.from({ length: options.count || 1 }, (_, index) => request(index)))
    .then(responses => ({ responses, packetCount }));
work.then(output => {
  console.log(JSON.stringify(output));
}).catch(error => {
  console.error(error.code, error.stack);
  process.exitCode = 1;
}).finally(() => {
  f.tunnel.stop();
  for (const socket of sockets) socket.destroy();
});
