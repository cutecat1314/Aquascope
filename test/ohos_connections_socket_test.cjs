// Unit tests for mihomo/app/ets/data/ConnectionsSocket.ets (P3 #9 reconnect behaviour).
//
// The module talks to `@ohos.net.webSocket` and to the global timer functions, so the
// fixture's stub table gets a fake socket factory and `setTimeout` is captured while a
// test drives the socket by hand. Nothing here touches the network; the real-kernel
// disconnect injection lives in mihomo/tools/verify-connections-reconnect-host.cjs.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA_DIR = path.join(ROOT, 'mihomo/app/ets/data');

class FakeSocket {
  constructor(control) {
    this.control = control;
    this.handlers = {};
    this.url = null;
    this.closed = false;
    this.connectCalls = 0;
  }

  on(event, handler) {
    this.handlers[event] = handler;
  }

  connect(url) {
    this.connectCalls++;
    this.url = url;
    this.control.sockets.push(this);
    return this.control.nextConnect(this);
  }

  close() {
    this.closed = true;
  }

  emit(event, ...args) {
    const handler = this.handlers[event];
    if (handler) {
      handler(...args);
    }
  }
}

function harness() {
  const control = {
    sockets: [],
    nextConnect: () => Promise.resolve({}),
  };
  const f = fixture();
  f.stubs['@ohos.net.webSocket'] = {
    default: { createWebSocket: () => new FakeSocket(control) },
  };
  const module = f.load('ConnectionsSocket', DATA_DIR);
  const frames = [];
  const states = [];
  const sink = {
    onFrame: json => frames.push(json),
    onState: (state, detail) => states.push({ state, detail }),
  };
  return { control, module, frames, states, sink };
}

// Capture the module's timers so backoff can be asserted without waiting for it.
function withTimers(body) {
  const realSet = globalThis.setTimeout;
  const realClear = globalThis.clearTimeout;
  const timers = new Map();
  let nextId = 1;
  globalThis.setTimeout = (callback, delay) => {
    const id = nextId++;
    timers.set(id, { callback, delay });
    return id;
  };
  globalThis.clearTimeout = id => {
    timers.delete(id);
  };
  const api = {
    pending: () => [...timers.values()].map(entry => entry.delay),
    runNext: () => {
      const [id, entry] = [...timers.entries()][0];
      timers.delete(id);
      entry.callback();
    },
  };
  return Promise.resolve()
    .then(() => body(api))
    .finally(() => {
      globalThis.setTimeout = realSet;
      globalThis.clearTimeout = realClear;
    });
}

// Microtask flush: the module handles `connect()` rejections in a promise callback.
async function flush() {
  for (let i = 0; i < 5; i++) {
    await Promise.resolve();
  }
}

function refuse(control) {
  control.nextConnect = () => Promise.reject(Object.assign(new Error('refused'), { message: 'refused' }));
}

function accept(control) {
  control.nextConnect = () => Promise.resolve({});
}

function failAttempt(socket) {
  socket.emit('error', { message: 'refused' });
  socket.emit('close', {}, { code: 1006, reason: '' });
}

test('the url carries the encoded token and the kernel interval', async () => {
  const h = harness();
  await withTimers(async () => {
    new h.module.ConnectionsSocket(9090, 's e/cret&x=1', h.sink).start();
    assert.equal(h.control.sockets.length, 1);
    assert.equal(h.control.sockets[0].url,
      'ws://127.0.0.1:9090/connections?token=s%20e%2Fcret%26x%3D1&interval=1000');
  });
});

test('a custom path drops the interval query (/traffic pushes on its own)', async () => {
  const h = harness();
  await withTimers(async () => {
    new h.module.ConnectionsSocket(9090, 'secret', h.sink, '/traffic', '').start();
    assert.equal(h.control.sockets.length, 1);
    assert.equal(h.control.sockets[0].url, 'ws://127.0.0.1:9090/traffic?token=secret');
  });
});

test('a live socket reports open and forwards text frames only', async () => {
  const h = harness();
  await withTimers(async () => {
    const socket = new h.module.ConnectionsSocket(9090, 'secret', h.sink);
    socket.start();
    const ws = h.control.sockets[0];
    ws.emit('open', {});
    ws.emit('message', {}, '{"connections":[]}');
    ws.emit('message', {}, new ArrayBuffer(4));
    assert.deepEqual(h.states.map(s => s.state), ['connecting', 'open', 'error']);
    assert.deepEqual(h.frames, ['{"connections":[]}']);
    assert.match(h.states[2].detail, /二进制帧/);
    assert.deepEqual(h.states[1].detail, '实时连接已建立');
    assert.equal(socket.isRunning(), true);
  });
});

test('a refused connection schedules exactly one reconnect (error + close + rejection)', async () => {
  const h = harness();
  await withTimers(async api => {
    refuse(h.control);
    const socket = new h.module.ConnectionsSocket(9090, 'secret', h.sink);
    socket.start();
    const ws = h.control.sockets[0];
    // The rejected connect() is handled in a microtask; error and close follow.
    await flush();
    failAttempt(ws);
    await flush();
    assert.deepEqual(api.pending(), [1000], 'one pending reconnect, not one per callback');
    assert.equal(ws.closed, true, 'the failed socket is abandoned');
    api.runNext();
    assert.equal(h.control.sockets.length, 2, 'exactly one retry socket');
    assert.equal(h.states.filter(s => s.state === 'connecting').length, 2);
    assert.equal(h.states[h.states.length - 1].detail, '正在连接（第 2 次）');
    // Late callbacks of the abandoned socket must not emit state or schedule anything.
    const before = h.states.length;
    ws.emit('message', {}, '{"late":true}');
    ws.emit('open', {});
    assert.equal(h.states.length, before);
    assert.deepEqual(h.frames, []);
    assert.deepEqual(api.pending(), []);
  });
});

test('error and close arriving before the connect rejection still schedule one reconnect', async () => {
  const h = harness();
  await withTimers(async api => {
    refuse(h.control);
    const socket = new h.module.ConnectionsSocket(9090, 'secret', h.sink);
    socket.start();
    const ws = h.control.sockets[0];
    // No flush first: the socket reports the failure through events, the promise settles after.
    failAttempt(ws);
    await flush();
    assert.deepEqual(api.pending(), [1000]);
    assert.equal(ws.closed, true, 'the failed socket is abandoned');
    api.runNext();
    assert.equal(h.control.sockets.length, 2);
    assert.equal(h.states.filter(s => s.state === 'connecting').length, 2);
    assert.equal(h.states[h.states.length - 1].detail, '正在连接（第 2 次）');
  });
});

test('backoff doubles per failure and caps at 10s', async () => {
  const h = harness();
  await withTimers(async api => {
    refuse(h.control);
    new h.module.ConnectionsSocket(9090, 'secret', h.sink).start();
    const delays = [];
    for (let i = 0; i < 6; i++) {
      const ws = h.control.sockets[h.control.sockets.length - 1];
      await flush();
      failAttempt(ws);
      await flush();
      const pending = api.pending();
      assert.equal(pending.length, 1);
      delays.push(pending[0]);
      api.runNext();
    }
    assert.deepEqual(delays, [1000, 2000, 4000, 8000, 10000, 10000]);
  });
});

test('a successful reconnect resets the backoff', async () => {
  const h = harness();
  await withTimers(async api => {
    refuse(h.control);
    new h.module.ConnectionsSocket(9090, 'secret', h.sink).start();
    await flush();
    failAttempt(h.control.sockets[0]);
    await flush();
    assert.deepEqual(api.pending(), [1000]);
    api.runNext();
    accept(h.control);
    const second = h.control.sockets[1];
    second.emit('open', {});
    failAttempt(second);
    await flush();
    assert.deepEqual(api.pending(), [1000], 'attempt counter restarted after a successful open');
  });
});

test('a server close while running reconnects once and reports the code', async () => {
  const h = harness();
  await withTimers(async api => {
    const socket = new h.module.ConnectionsSocket(9090, 'secret', h.sink);
    socket.start();
    const ws = h.control.sockets[0];
    ws.emit('open', {});
    ws.emit('close', {}, { code: 1001, reason: 'going away' });
    assert.deepEqual(api.pending(), [1000]);
    const closed = h.states[h.states.length - 1];
    assert.equal(closed.state, 'closed');
    assert.match(closed.detail, /1001/);
  });
});

test('missing close result or error object does not throw', async () => {
  const h = harness();
  await withTimers(async api => {
    new h.module.ConnectionsSocket(9090, 'secret', h.sink).start();
    const ws = h.control.sockets[0];
    ws.emit('close', undefined, undefined);
    assert.equal(h.states[h.states.length - 1].detail, '连接关闭（0）');
    assert.deepEqual(api.pending(), [1000]);
    api.runNext();
    h.control.sockets[1].emit('error', undefined);
    assert.equal(h.states[h.states.length - 1].state, 'error');
    assert.equal(h.states[h.states.length - 1].detail, '连接错误');
  });
});

test('stop cancels a pending reconnect and ignores late callbacks', async () => {
  const h = harness();
  await withTimers(async api => {
    refuse(h.control);
    const socket = new h.module.ConnectionsSocket(9090, 'secret', h.sink);
    socket.start();
    const ws = h.control.sockets[0];
    await flush();
    failAttempt(ws);
    await flush();
    assert.deepEqual(api.pending(), [1000]);
    socket.stop();
    assert.deepEqual(api.pending(), []);
    assert.equal(socket.isRunning(), false);
    assert.equal(h.states[h.states.length - 1].state, 'paused');
    const before = h.states.length;
    ws.emit('close', {}, { code: 1006 });
    ws.emit('message', {}, '{"late":true}');
    assert.equal(h.states.length, before);
    assert.deepEqual(h.frames, []);
    assert.equal(h.control.sockets.length, 1, 'no retry socket after stop');
  });
});

test('stop while connected closes the socket and start begins a fresh attempt', async () => {
  const h = harness();
  await withTimers(async () => {
    const socket = new h.module.ConnectionsSocket(9090, 'secret', h.sink);
    socket.start();
    const ws = h.control.sockets[0];
    ws.emit('open', {});
    socket.stop();
    assert.equal(ws.closed, true);
    assert.equal(socket.isRunning(), false);
    socket.start();
    assert.equal(h.control.sockets.length, 2);
    assert.equal(h.states[h.states.length - 1].detail, '正在连接（第 1 次）');
    socket.stop();
    socket.stop();
    assert.equal(h.control.sockets.length, 2, 'a second stop is a no-op');
  });
});
