#!/usr/bin/env node
// Real-kernel host gate for the connections WebSocket client (P3 #9).
//
// Drives mihomo/app/ets/data/ConnectionsSocket.ets against a real mihomo v1.19.35 kernel
// over a Node `WebSocket` shim for `@ohos.net.webSocket`, and injects disconnects by
// killing and restarting the kernel process:
//
//   1. a live socket delivers JSON frames at the kernel `interval=1000` cadence;
//   2. a killed kernel produces ONE retry socket per failed attempt (the regression:
//      connect() rejection + error + close used to open three sockets at once);
//   3. the retry delays follow 1s -> 2s -> 4s and never stack;
//   4. a restarted kernel is picked up again and frames resume;
//   5. stop() leaves no pending retry;
//   6. a wrong token keeps retrying without crashing and never yields a frame.
//
// Usage: node mihomo/tools/verify-connections-reconnect-host.cjs
// Requires build\tmp\mcp-kernel\mihomo.exe.
'use strict';

const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');
const { fixture } = require(path.resolve(__dirname, '../../test/support/ohos_runtime.cjs'));

const ROOT = path.resolve(__dirname, '../..');
const KERNEL = path.join(ROOT, 'build/tmp/mcp-kernel/mihomo.exe');
const WORK = path.join(ROOT, 'build/tmp/connections-reconnect-host');
const SECRET = 'conn-reconnect-secret';
const BAD_SECRET = 'conn-reconnect-wrong';
const KERNEL_WAIT_MS = 30000;

const control = { sockets: [], connects: [] };

class ShimSocket {
  constructor() {
    this.handlers = {};
    this.native = null;
    this.closed = false;
    control.sockets.push(this);
  }

  on(event, handler) {
    this.handlers[event] = handler;
  }

  emit(event, ...args) {
    const handler = this.handlers[event];
    if (handler) {
      handler(...args);
    }
  }

  connect(url) {
    control.connects.push({ url, at: Date.now() });
    return new Promise((resolve, reject) => {
      let settled = false;
      const native = new WebSocket(url);
      this.native = native;
      native.addEventListener('open', () => {
        if (!settled) {
          settled = true;
          resolve({});
        }
        this.emit('open', {});
      });
      native.addEventListener('message', event => {
        this.emit('message', {}, typeof event.data === 'string' ? event.data : String(event.data));
      });
      native.addEventListener('error', () => {
        const err = { message: 'websocket error' };
        if (!settled) {
          settled = true;
          reject(err);
        }
        this.emit('error', err);
      });
      native.addEventListener('close', event => {
        const err = { message: `websocket closed ${event.code}` };
        if (!settled) {
          settled = true;
          reject(err);
        }
        this.emit('close', {}, { code: event.code, reason: event.reason });
      });
    });
  }

  close() {
    this.closed = true;
    try {
      if (this.native) {
        this.native.close();
      }
    } catch (err) {
      // already closed
    }
  }
}

function loadModule() {
  const f = fixture();
  f.stubs['@ohos.net.webSocket'] = { default: { createWebSocket: () => new ShimSocket() } };
  return {
    ConnectionsSocket: f.load('ConnectionsSocket', path.join(ROOT, 'mihomo/app/ets/data')).ConnectionsSocket,
    model: f.load('ConnectionsModel', path.join(ROOT, 'mihomo/app/ets/data')),
  };
}

/** Every real frame must pass the page's parser without throwing. */
function assertFramesParse(model, frames) {
  for (const frame of frames) {
    let result;
    try {
      result = model.applyConnectionsFrame([], frame.json, Date.now(), 200);
    } catch (err) {
      throw new Error(`frame threw in applyConnectionsFrame: ${err && err.message ? err.message : err}`);
    }
    assert.equal(result.ok, true, `frame rejected by the model: ${result.error} :: ${frame.json.slice(0, 120)}`);
    assert.ok(Array.isArray(result.frame.rows), 'rows is an array');
  }
  return frames.length;
}

/** Opens a proxied request the target never answers, so the kernel keeps one connection. */
async function holdConnection(mixedPort) {
  const targetPort = await freePort();
  const server = net.createServer(() => {
    // accept and never respond: the connection stays open
  });
  await new Promise(resolve => server.listen(targetPort, '127.0.0.1', resolve));
  const client = net.connect(mixedPort, '127.0.0.1');
  client.on('error', () => {
    // the kernel may refuse; the caller asserts on the frames instead
  });
  client.write(`GET http://127.0.0.1:${targetPort}/ HTTP/1.1\r\nHost: 127.0.0.1:${targetPort}\r\n\r\n`);
  return {
    close: () => {
      client.destroy();
      server.close();
    },
  };
}

function freePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

function sleep(ms) {
  return new Promise(resolve => setTimeout(resolve, ms));
}

async function waitFor(label, predicate, timeoutMs) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await predicate()) {
      return;
    }
    await sleep(100);
  }
  throw new Error(`timeout waiting for ${label}`);
}

function progress(message) {
  process.stderr.write(`[connections-reconnect] ${message}\n`);
}

function writeConfig(port, mixedPort) {
  fs.rmSync(WORK, { recursive: true, force: true });
  fs.mkdirSync(WORK, { recursive: true });
  const configPath = path.join(WORK, 'config.yaml');
  const yaml = [
    `mixed-port: ${mixedPort}`,
    'allow-lan: false',
    'mode: rule',
    'log-level: silent',
    'ipv6: false',
    `external-controller: 127.0.0.1:${port}`,
    `secret: ${SECRET}`,
    'dns:',
    '  enable: false',
    'tun:',
    '  enable: false',
    'rules:',
    '  - MATCH,DIRECT',
    '',
  ].join('\n');
  fs.writeFileSync(configPath, yaml);
  return configPath;
}

async function startKernel(port, mixedPort) {
  const configPath = writeConfig(port, mixedPort);
  const proc = spawn(KERNEL, ['-d', path.join(WORK, 'data'), '-f', configPath], { stdio: 'ignore' });
  await waitFor('kernel /version', () => versionOk(port, SECRET), KERNEL_WAIT_MS);
  return proc;
}

function versionOk(port, secret) {
  return fetch(`http://127.0.0.1:${port}/version`, {
    headers: { Authorization: `Bearer ${secret}` },
  }).then(res => res.ok, () => false);
}

async function stopKernel(proc) {
  if (!proc || proc.exitCode !== null) {
    return;
  }
  const exited = new Promise(resolve => {
    proc.once('exit', resolve);
    setTimeout(() => {
      try {
        proc.kill('SIGKILL');
      } catch (err) {
        // already gone
      }
    }, 5000);
  });
  proc.kill();
  await exited;
}

function sinkOf() {
  const states = [];
  const frames = [];
  return {
    states,
    frames,
    sink: {
      onFrame: json => frames.push({ json, at: Date.now() }),
      onState: (state, detail) => states.push({ state, detail, at: Date.now() }),
    },
  };
}

function maxSocketsInWindow(ms) {
  const times = control.sockets.map((_, index) => control.connects[index]?.at ?? 0);
  let worst = 0;
  for (let i = 0; i < times.length; i++) {
    let count = 0;
    for (let j = i; j < times.length && times[j] - times[i] <= ms; j++) {
      count++;
    }
    worst = Math.max(worst, count);
  }
  return worst;
}

async function main() {
  if (!fs.existsSync(KERNEL)) {
    console.log(`CONNECTIONS_RECONNECT_HOST_FAIL kernel exe missing: ${KERNEL}`);
    process.exit(1);
  }
  if (typeof WebSocket !== 'function') {
    console.log('CONNECTIONS_RECONNECT_HOST_FAIL node global WebSocket unavailable');
    process.exit(1);
  }
  let checks = 0;
  const { ConnectionsSocket, model } = loadModule();
  const port = await freePort();
  const mixedPort = await freePort();
  let kernel = null;

  try {
    progress(`starting kernel on 127.0.0.1:${port}`);
    kernel = await startKernel(port, mixedPort);
    checks++;

    const live = sinkOf();
    const socket = new ConnectionsSocket(port, SECRET, live.sink);
    socket.start();
    progress('waiting for the first frame');
    await waitFor('first frame', () => live.frames.length >= 1, 15000);
    progress(`first frame: ${live.frames[0].json.slice(0, 240)}`);
    const first = JSON.parse(live.frames[0].json);
    assert.equal(typeof first.downloadTotal, 'number', 'frame carries downloadTotal');
    assert.equal(typeof first.uploadTotal, 'number', 'frame carries uploadTotal');
    assert.ok(first.connections === null || Array.isArray(first.connections),
      'idle frames use connections: null, active frames use an array');
    assert.ok(live.states.some(s => s.state === 'open'), 'open state reported');
    assertFramesParse(model, live.frames);
    checks++;

    await waitFor('three frames', () => live.frames.length >= 4, 15000);
    const gaps = [];
    for (let i = 1; i < 4; i++) {
      gaps.push(live.frames[i].at - live.frames[i - 1].at);
    }
    for (const gap of gaps) {
      assert.ok(gap >= 600 && gap <= 1600, `frame cadence near 1000ms, got ${gap}`);
    }
    checks++;

    progress('holding one proxied connection to get a non-empty snapshot');
    const held = await holdConnection(mixedPort);
    try {
      await waitFor('an active connection in a frame', () => live.frames.some(frame => {
        try {
          const parsed = JSON.parse(frame.json);
          return Array.isArray(parsed.connections) && parsed.connections.length > 0;
        } catch (err) {
          return false;
        }
      }), 20000);
      const active = live.frames.filter(frame => {
        const parsed = JSON.parse(frame.json);
        return Array.isArray(parsed.connections) && parsed.connections.length > 0;
      });
      const parsed = model.applyConnectionsFrame([], active[active.length - 1].json, Date.now(), 200);
      assert.equal(parsed.ok, true, `active frame rejected: ${parsed.error}`);
      assert.ok(parsed.frame.rows.length >= 1, 'active frame renders at least one row');
      assert.ok(typeof parsed.frame.rows[0].id === 'string' && parsed.frame.rows[0].id.length > 0,
        'rendered row carries a kernel connection id');
      assertFramesParse(model, live.frames);
      checks++;
    } finally {
      held.close();
    }

    progress('killing the kernel to inject a disconnect');
    // --- disconnect injection: kill the kernel ---
    await stopKernel(kernel);
    kernel = null;
    const killedAt = Date.now();
    await waitFor('three retries after the kill', () => control.connects.length >= 4, 25000);
    const gapsAfterKill = [control.connects[1].at - killedAt];
    for (let i = 2; i < 4; i++) {
      gapsAfterKill.push(control.connects[i].at - control.connects[i - 1].at);
    }
    progress(`after kill: sockets=${control.sockets.length} connects=${control.connects.length} ` +
      `errors=${live.states.filter(s => s.state === 'error').length} gaps=${gapsAfterKill.join('/')}`);
    assert.equal(control.sockets.length, control.connects.length, 'one socket per attempt');
    assert.equal(maxSocketsInWindow(500), 1, 'no burst of duplicate sockets for a single failure');
    assert.equal(control.sockets.filter(s => s.closed).length >= 3, true, 'failed sockets are abandoned');
    checks++;

    const expected = [1000, 2000, 4000];
    gapsAfterKill.forEach((gap, index) => {
      const want = expected[index];
      assert.ok(gap >= want * 0.7 && gap <= want * 1.6 + 400, `retry ${index + 1} backoff near ${want}ms, got ${gap}`);
    });
    checks++;

    progress('restarting the kernel');
    // --- recovery: restart the kernel on the same port ---
    kernel = await startKernel(port, mixedPort);
    const framesBefore = live.frames.length;
    await waitFor('frame after restart', () => live.frames.length > framesBefore, 25000);
    assert.ok(live.states.some(s => s.state === 'open' && s.at > control.connects[control.connects.length - 1].at - 1),
      'socket reopened after the kernel came back');
    assertFramesParse(model, live.frames);
    checks++;

    progress('checking stop()');
    // --- stop() leaves no pending retry ---
    const socketsAtStop = control.sockets.length;
    socket.stop();
    assert.equal(socket.isRunning(), false);
    assert.equal(live.states[live.states.length - 1].state, 'paused');
    await sleep(3000);
    assert.equal(control.sockets.length, socketsAtStop, 'no retry socket after stop()');
    const framesAtStop = live.frames.length;
    await sleep(1500);
    assert.equal(live.frames.length, framesAtStop, 'no frame after stop()');
    checks++;

    progress('checking a wrong token');
    // --- wrong token: retries without crashing, never a frame ---
    const bad = sinkOf();
    const badSocket = new ConnectionsSocket(port, BAD_SECRET, bad.sink);
    const socketsBeforeBad = control.sockets.length;
    badSocket.start();
    await waitFor('wrong-token failure', () => bad.states.some(s => s.state === 'error'), 15000);
    await waitFor('wrong-token retry', () => control.sockets.length >= socketsBeforeBad + 2, 15000);
    assert.equal(bad.frames.length, 0, 'a wrong token never yields a frame');
    assert.equal(maxSocketsInWindow(500), 1, 'wrong-token failures do not stack sockets');
    badSocket.stop();
    const socketsAfterBadStop = control.sockets.length;
    await sleep(2500);
    assert.equal(control.sockets.length, socketsAfterBadStop, 'no retry after the wrong-token stop()');
    checks++;

    console.log(`CONNECTIONS_RECONNECT_HOST_OK checks=${checks} port=${port} frames=${live.frames.length} ` +
      `retryGaps=${gapsAfterKill.join('/')} sockets=${control.sockets.length}`);
  } catch (err) {
    console.log(`CONNECTIONS_RECONNECT_HOST_FAIL ${err && err.message ? err.message : err}`);
    process.exitCode = 1;
  } finally {
    await stopKernel(kernel);
    process.exit(process.exitCode || 0);
  }
}

main();
