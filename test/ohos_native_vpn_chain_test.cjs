// Host end-to-end check for the on-device capture path.
//
// The real HarmonyOS VPN tunnel (ohos/entry/src/main/ets/vpn/VpnTunnel.ets) is
// executed against the production native capture backend, the same listener the
// N-API layer starts on the device. The assertions compare three views of the
// same exchange: the bytes the client receives, the rows the production capture
// index lists and the bytes the production body service returns.
const assert = require('node:assert/strict');
const { test, before, after } = require('node:test');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const https = require('node:https');
const os = require('node:os');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const harnessPath = path.join(root, 'build', 'native-host', 'aquascope_proxy_host.exe');
const driverPath = path.join(root, 'test', 'support', 'ohos_capture_driver.cjs');

function hostEnvironment() {
  // The host build links the compiler runtime, so the harness needs the same
  // runtime directory that the CI script puts on PATH.
  const env = { ...process.env };
  const candidates = [process.env.AQUASCOPE_TEST_HOST_RUNTIME_DIR,
                      'C:/msys64/ucrt64/bin'];
  for (const candidate of candidates) {
    if (candidate && fs.existsSync(candidate)) {
      env.PATH = candidate + ';' + (env.PATH || '');
      break;
    }
  }
  return env;
}

function startHarness() {
  assert.ok(fs.existsSync(harnessPath),
    'proxy host harness missing; run tool/build_ohos_native.ps1 -Mode Host first');
  const storage = fs.mkdtempSync(path.join(os.tmpdir(), 'aquascope-vpn-chain-'));
  const child = spawn(harnessPath, ['--root', storage],
    { stdio: ['pipe', 'pipe', 'pipe'], env: hostEnvironment() });
  const pending = [];
  const queued = [];
  let buffer = '';
  let diagnostics = '';
  child.stdout.setEncoding('utf8');
  child.stdout.on('data', chunk => {
    buffer += chunk;
    let index = buffer.indexOf('\n');
    while (index >= 0) {
      const line = buffer.slice(0, index);
      buffer = buffer.slice(index + 1);
      if (pending.length) {
        pending.shift()(line);
      } else {
        queued.push(line);
      }
      index = buffer.indexOf('\n');
    }
  });
  child.stderr.setEncoding('utf8');
  child.stderr.on('data', chunk => { diagnostics += chunk; });
  const fail = error => {
    while (pending.length) pending.shift()(null);
    if (!error) return;
    diagnostics += String(error.message || error);
  };
  child.on('error', fail);
  child.on('exit', code => {
    if (code !== 0) fail(new Error('harness exited with code ' + code));
  });
  const nextLine = () => new Promise((resolve, reject) => {
    if (queued.length) {
      resolve(queued.shift());
      return;
    }
    const timer = setTimeout(
      () => reject(new Error('harness did not answer: ' + diagnostics)), 30000);
    pending.push(line => {
      clearTimeout(timer);
      if (line === null) {
        reject(new Error('harness stopped: ' + diagnostics));
        return;
      }
      resolve(line);
    });
  });
  return {
    child,
    storage,
    diagnostics: () => diagnostics,
    ready: nextLine().then(line => JSON.parse(line)),
    call(method, payload = '') {
      child.stdin.write(JSON.stringify({ method, payload }) + '\n');
      return nextLine().then(line => JSON.parse(line));
    },
    async close() {
      child.stdin.write('quit\n');
      child.stdin.end();
      await new Promise(resolve => child.on('close', resolve));
      fs.rmSync(storage, { recursive: true, force: true });
    },
  };
}

function runDriver(options) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [driverPath, JSON.stringify(options)],
      { cwd: root });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', chunk => { stdout += chunk; });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.on('close', code => {
      if (code !== 0) {
        reject(new Error('VPN driver failed (' + code + '): ' + stderr));
        return;
      }
      try {
        resolve(JSON.parse(stdout));
      } catch (error) {
        reject(new Error('VPN driver output unreadable: ' + stdout + stderr));
      }
    });
  });
}

function startOrigin(body, secure) {
  return new Promise((resolve, reject) => {
    const handler = (request, response) => {
      if (response.writableEnded || response.destroyed) return;
      response.writeHead(200, {
        'Content-Type': 'text/plain; charset=utf-8',
        'Content-Length': body.length,
      });
      response.end(body);
    };
    const server = secure
      ? https.createServer(secure, handler)
      : http.createServer(handler);
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}


// A WebSocket origin that echoes every client frame back, so the tunnel has
// to relay a long lived upgraded connection in both directions.
function startWebSocketOrigin() {
  return new Promise((resolve, reject) => {
    const server = http.createServer();
    server.on('upgrade', (request, socket) => {
      const key = request.headers['sec-websocket-key'];
      const accept = crypto.createHash('sha1')
        .update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
        .digest('base64');
      socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n'
        + 'Connection: Upgrade\r\nSec-WebSocket-Accept: ' + accept + '\r\n\r\n');
      let buffer = Buffer.alloc(0);
      socket.on('data', chunk => {
        buffer = Buffer.concat([buffer, chunk]);
        while (buffer.length >= 2) {
          const opcode = buffer[0] & 15;
          const masked = (buffer[1] & 128) !== 0;
          let length = buffer[1] & 127;
          let offset = 2;
          if (length === 126) {
            length = buffer.readUInt16BE(2);
            offset = 4;
          } else if (length === 127) {
            length = Number(buffer.readBigUInt64BE(2));
            offset = 10;
          }
          const maskOffset = offset;
          if (masked) offset += 4;
          if (buffer.length < offset + length) return;
          const payload = Buffer.from(buffer.subarray(offset, offset + length));
          if (masked) {
            const mask = buffer.subarray(maskOffset, maskOffset + 4);
            for (let index = 0; index < payload.length; index++) {
              payload[index] ^= mask[index % 4];
            }
          }
          buffer = buffer.subarray(offset + length);
          if (opcode === 1 || opcode === 2) {
            const header = Buffer.from([0x80 | opcode]);
            const size = payload.length < 126
              ? Buffer.from([payload.length])
              : Buffer.from([126, payload.length >> 8, payload.length & 255]);
            socket.write(Buffer.concat([header, size, payload]));
          } else if (opcode === 8) {
            socket.end();
            return;
          }
        }
      });
    });
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

// A chunked event stream origin; the tunnel must forward the first event
// before the stream is closed. The payload is shared with the assertion so a
// single literal cannot drift between the origin and the expectation.
const SSE_EVENT = 'data: 鸿蒙事件\n\n';
function startEventOrigin() {
  return new Promise((resolve, reject) => {
    const server = http.createServer((request, response) => {
      response.writeHead(200, { 'Content-Type': 'text/event-stream' });
      response.write(SSE_EVENT);
      setTimeout(() => response.end(), 60);
    });
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

function hexPreview(bytes) {
  const lines = [];
  for (let offset = 0; offset < bytes.length; offset += 16) {
    const slice = bytes.subarray(offset, offset + 16);
    const cells = [...slice].map(value => value.toString(16).padStart(2, '0'));
    lines.push(offset.toString(16).padStart(8, '0') + '  ' + cells.join(' ') + '\n');
  }
  return lines.join('');
}

async function capturedRow(harness, fragment) {
  const snapshot = await harness.call('getSnapshot');
  assert.ok(snapshot.ok, 'production snapshot failed: ' + snapshot.error);
  const rows = JSON.parse(snapshot.output).items;
  return rows.find(item => item.url.includes(fragment));
}

let harness;
let origin;
let originPort;

before(async () => {
  harness = startHarness();
  const hello = await harness.ready;
  assert.ok(hello.proxy > 0, 'production backend did not publish a proxy port');
  const body = Buffer.from('观澜 capture chain 逐字节保真\n', 'utf8');
  origin = await startOrigin(body, null);
  originPort = origin.address().port;
});

after(async () => {
  if (origin) await new Promise(resolve => origin.close(resolve));
  if (harness) await harness.close();
});

test('the ArkTS tunnel reaches the production backend and captures the exchange', async () => {
  const hello = await harness.ready;
  const result = await runDriver({
    proxyPort: hello.proxy,
    targetPort: originPort,
    path: '/plain',
  });
  assert.equal(result.responses.length, 1);
  const received = Buffer.from(result.responses[0].response, 'base64');
  assert.ok(received.subarray(0, 12).toString().startsWith('HTTP/1.1 200'),
    'client did not receive a 200 response: ' + received.subarray(0, 80).toString());
  const expected = Buffer.from('观澜 capture chain 逐字节保真\n', 'utf8');
  assert.ok(received.includes(expected),
    'client response body differs from the origin payload');

  const row = await capturedRow(harness, '/plain');
  assert.ok(row, 'production capture index did not list the tunnelled request');
  assert.equal(row.method, 'GET');
  assert.equal(row.status, 200);
  assert.equal(row.url,
    'http://127.0.0.1:' + originPort + '/plain?index=0');

  const response = await harness.call('getBody', JSON.stringify({
    id: row.id,
    side: 'response',
    mode: 'auto',
  }));
  assert.ok(response.ok, 'production body service failed: ' + response.error);
  const body = JSON.parse(response.output);
  assert.equal(body.mode, 'text');
  assert.equal(body.text, expected.toString('utf8'));
  assert.equal(body.sourceTotal, expected.length);

  const detail = await harness.call('getDetail', JSON.stringify({
    id: row.id,
    side: 'response',
  }));
  assert.ok(detail.ok, 'production detail failed: ' + detail.error);
  const headers = JSON.parse(detail.output).headers;
  assert.ok(headers.some(header => header.name.toLowerCase() === 'content-type'),
    'captured response headers are missing');
});

test('a posted body is captured on the request side byte for byte', async () => {
  const hello = await harness.ready;
  const posted = Buffer.from('请求正文 · 逐字节保真\n', 'utf8');
  const result = await runDriver({
    proxyPort: hello.proxy,
    targetPort: originPort,
    path: '/upload',
    body: posted.toString('utf8'),
  });
  assert.equal(result.responses.length, 1);

  const row = await capturedRow(harness, '/upload');
  assert.ok(row, 'posted request was not captured');
  assert.equal(row.method, 'POST');

  const request = await harness.call('getBody', JSON.stringify({
    id: row.id,
    side: 'request',
    mode: 'auto',
  }));
  assert.ok(request.ok, 'request body failed: ' + request.error);
  const body = JSON.parse(request.output);
  assert.equal(body.mode, 'text');
  assert.equal(body.text, posted.toString('utf8'));
  assert.equal(body.sourceTotal, posted.length);

  const detail = await harness.call('getDetail', JSON.stringify({
    id: row.id,
    side: 'request',
  }));
  assert.ok(detail.ok, 'request detail failed: ' + detail.error);
  const headers = JSON.parse(detail.output).headers;
  const host = headers.find(header => header.name.toLowerCase() === 'host');
  assert.ok(host, 'captured request headers are missing Host');
  assert.equal(host.value, '127.0.0.1:' + originPort);
  const length = headers.find(header => header.name.toLowerCase() === 'content-length');
  assert.ok(length, 'captured request headers are missing Content-Length');
  assert.equal(length.value, String(posted.length));
});

test('binary payloads keep their bytes through the tunnel and the capture store', async () => {
  const hello = await harness.ready;
  const payload = Buffer.from([0x00, 0x01, 0xff, 0xfe, 0x7f, 0x80, 0x00, 0x42]);
  const server = await startOrigin(payload, null);
  try {
    const result = await runDriver({
      proxyPort: hello.proxy,
      targetPort: server.address().port,
      path: '/binary',
    });
    assert.equal(result.responses.length, 1);
    const received = Buffer.from(result.responses[0].response, 'base64');
    assert.ok(received.includes(payload), 'binary payload changed on the wire');

    const row = await capturedRow(harness, '/binary');
    assert.ok(row, 'binary request was not captured');
    const body = await harness.call('getBody', JSON.stringify({
      id: row.id,
      side: 'response',
      mode: 'auto',
    }));
    assert.ok(body.ok, 'binary body failed: ' + body.error);
    const parsed = JSON.parse(body.output);
    assert.equal(parsed.mode, 'hex');
    assert.equal(parsed.text, hexPreview(payload));
    assert.equal(parsed.sourceTotal, payload.length);
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
});

test('HTTPS through the tunnel is decrypted and captured with the same bytes', async () => {
  const hello = await harness.ready;
  const body = Buffer.from('观澜 TLS 明文正文一致\n', 'utf8');
  const server = await startOrigin(body, {
    cert: fs.readFileSync(hello.originCert),
    key: fs.readFileSync(hello.originKey),
  });
  try {
    const result = await runDriver({
      proxyPort: hello.proxy,
      targetPort: server.address().port,
      path: '/secure',
      secure: true,
      caPath: hello.ca,
    });
    assert.equal(result.responses.length, 1);
    assert.equal(result.responses[0].authorized, true,
      'client did not trust the proxy certificate');
    const received = Buffer.from(result.responses[0].response, 'base64');
    assert.ok(received.includes(body), 'decrypted body differs on the wire');

    const row = await capturedRow(harness, '/secure');
    assert.ok(row, 'https request was not captured');
    assert.equal(row.status, 200);
    const captured = await harness.call('getBody', JSON.stringify({
      id: row.id,
      side: 'response',
      mode: 'auto',
    }));
    assert.ok(captured.ok, 'https body failed: ' + captured.error);
    assert.equal(JSON.parse(captured.output).text, body.toString('utf8'));
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
});

test('a WebSocket upgrade survives the tunnel and relays frames both ways', async () => {
  const hello = await harness.ready;
  const server = await startWebSocketOrigin();
  try {
    const result = await runDriver({
      proxyPort: hello.proxy,
      targetPort: server.address().port,
      websocket: true,
    });
    assert.equal(result.frames.length, 2);
    assert.equal(Buffer.from(result.frames[0].data, 'base64').toString('utf8'),
      '鸿蒙 WebSocket');
    assert.deepEqual([...Buffer.from(result.frames[1].data, 'base64')],
      [0, 128, 255]);
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
});

test('an event stream reaches the client before the stream is closed', async () => {
  const hello = await harness.ready;
  const server = await startEventOrigin();
  try {
    const result = await runDriver({
      proxyPort: hello.proxy,
      targetPort: server.address().port,
      path: '/events',
    });
    assert.equal(result.responses.length, 1);
    const received = Buffer.from(result.responses[0].response, 'base64');
    assert.ok(received.includes(Buffer.from(SSE_EVENT, 'utf8')),
      'the first event did not reach the client');
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
});

test('HTTP/2 prior knowledge survives the tunnel', async () => {
  const hello = await harness.ready;
  const result = await runDriver({
    proxyPort: hello.proxy,
    http2: true,
  });
  assert.equal(result.responses.length, 1);
  assert.equal(result.responses[0].status, 200);
  // The driver reports bodies as base64, so decode before looking for the
  // plaintext marker the origin wrote.
  const body = Buffer.from(result.responses[0].response, 'base64').toString('utf8');
  assert.ok(body.includes('ohos-chain:'),
    'the h2 response body did not arrive: ' + body.slice(0, 120));
});

// Browsers reach HTTPS origins over HTTP/2 negotiated with ALPN, so the
// decrypted path has to terminate h2 on the client leg and still record one
// capture row per stream instead of a single opaque CONNECT.
test('HTTPS with ALPN h2 is decrypted and captured per stream', async () => {
  const hello = await harness.ready;
  const http2 = require('node:http2');
  const served = new Map();
  const origin = http2.createSecureServer({
    allowHTTP1: true,
    cert: fs.readFileSync(hello.originCert),
    key: fs.readFileSync(hello.originKey),
  });
  // The proxy keeps the negotiated upstream h2 connection in its pool after
  // the exchange. Server.close() waits for every session to end, so an idle
  // pooled leg would otherwise hang the suite forever; destroy the sessions
  // the proxy opened before closing the origin.
  const sessions = new Set();
  origin.on('session', session => {
    sessions.add(session);
    session.on('close', () => sessions.delete(session));
  });
  // The proxy terminates the client h2 leg and negotiates ALPN h2 upstream, so
  // this origin must answer on the h2 surface; allowHTTP1 keeps the handler
  // usable for a downgraded client.
  const bodyFor = path => {
    const body = Buffer.from(`观澜 h2 流 ${path}\n`, 'utf8');
    served.set(path, body);
    return body;
  };
  origin.on('stream', (stream, headers) => {
    const body = bodyFor(headers[':path']);
    stream.respond({
      ':status': 200,
      'content-type': 'text/plain; charset=utf-8',
      'content-length': body.length,
    });
    stream.end(body);
  });
  await new Promise(resolve => origin.listen(0, '127.0.0.1', resolve));
  try {
    const result = await runDriver({
      proxyPort: hello.proxy,
      targetPort: origin.address().port,
      path: '/h2tls',
      secure: true,
      caPath: hello.ca,
      alpn: ['h2'],
      http2: true,
      count: 2,
    });
    assert.equal(result.responses.length, 2);
    const rows = [];
    for (const response of result.responses) {
      assert.equal(response.status, 200, 'h2 stream ' + response.index + ' failed');
      const path = `/h2tls?index=${response.index}`;
      const expected = served.get(path);
      assert.ok(expected, 'the origin never saw ' + path);
      const received = Buffer.from(response.response, 'base64');
      assert.ok(received.equals(expected), 'decrypted h2 body differs on the wire');
      const row = await capturedRow(harness, path);
      assert.ok(row, 'h2 stream was not captured: ' + path);
      assert.equal(row.status, 200);
      rows.push(row);
    }
    assert.notEqual(rows[0].id, rows[1].id,
      'both h2 streams collapsed into one capture row');
    for (const row of rows) {
      const captured = await harness.call('getBody', JSON.stringify({
        id: row.id,
        side: 'response',
        mode: 'auto',
      }));
      assert.ok(captured.ok, 'h2 body failed: ' + captured.error);
      assert.equal(JSON.parse(captured.output).text,
        served.get(row.url.slice(row.url.indexOf('/h2tls'))).toString('utf8'));
    }
  } finally {
    for (const session of sessions) session.destroy();
    await new Promise(resolve => origin.close(resolve));
  }
});

