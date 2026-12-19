#!/usr/bin/env node
// Real-kernel host gate for the delay tests on the proxy-group page.
//
// The page has two delay paths and both are easy to get wrong without a kernel:
//
//   1. single member  -> GET /proxies/{name}/delay   (hub/route/proxies.go:106)
//   2. whole group    -> GET /group/{name}/delay     (hub/route/groups.go:53)
//
// This gate drives mihomo/app/ets/data/ProxyGroupModel.ets against a real
// mihomo v1.19.35 kernel with local fixtures (an origin, two slow HTTP proxies
// and one dead port), and asserts the behaviour the page depends on:
//
//   * a group answer is a BARE map that only contains members that answered, so
//     an absent member means "timed out" (GroupBase.URLTest, groupbase.go:237);
//   * an all-failed group answers 504 and the page must mark every member timed out;
//   * a Selector keeps `now`; a URLTest group is ForceSet("") first and re-selects
//     the fastest member, so the page has to re-read `now` after the test;
//   * a URLTest group ignores the `url` query and measures its own `url`, while a
//     Selector/Fallback group uses the query `url`;
//   * the expected-status query parameter is `expected` (empty = any status);
//   * a non-group name answers 404, a missing/unparsable `timeout` answers 400;
//   * a single member that answers slowly succeeds only when the client waits
//     longer than the kernel timeout (MihomoApi passes timeoutMs + 2000).
//
// Usage: node mihomo/tools/verify-group-delay-host.cjs
// Requires build\tmp\mcp-kernel\mihomo.exe.
'use strict';

const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const net = require('node:net');
const path = require('node:path');
const { fixture } = require(path.resolve(__dirname, '../../test/support/ohos_runtime.cjs'));

const ROOT = path.resolve(__dirname, '../..');
const KERNEL = path.join(ROOT, 'build/tmp/mcp-kernel/mihomo.exe');
const WORK = path.join(ROOT, 'build/tmp/group-delay-host');
const SECRET = 'group-delay-secret';
const KERNEL_WAIT_MS = 30000;
const KERNEL_TIMEOUT_MS = 5000;
const SLOW_MS = 400;
const SLOWER_MS = 4000;

function progress(message) {
  process.stderr.write(`[group-delay] ${message}\n`);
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

/** A server that answers 204 (any method) after `delayMs`. */
function startResponder(delayMs) {
  const server = http.createServer((req, res) => {
    const finish = () => {
      if (res.writableEnded || res.destroyed) {
        return;
      }
      res.writeHead(204);
      res.end();
    };
    if (delayMs <= 0) {
      finish();
    } else {
      setTimeout(finish, delayMs);
    }
  });
  return new Promise((resolve, reject) => {
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => {
      resolve({ port: server.address().port, close: () => server.close() });
    });
  });
}

/**
 * A minimal HTTP proxy for the `type: http` members. mihomo's http outbound always
 * tunnels with CONNECT (adapter/outbound/http.go:98), even for a plain http://
 * target, so the fixture has to answer the CONNECT and then the tunnelled request.
 */
function startConnectProxy(delayMs, allowedPort) {
  const server = net.createServer(socket => {
    let buffered = Buffer.alloc(0);
    let tunnelled = false;
    let timer = null;
    const onData = chunk => {
      buffered = Buffer.concat([buffered, chunk]);
      for (;;) {
        const end = buffered.indexOf('\r\n\r\n');
        if (end < 0) {
          return;
        }
        const head = buffered.subarray(0, end).toString('latin1');
        buffered = buffered.subarray(end + 4);
        if (!tunnelled) {
          if (!head.startsWith('CONNECT ')) {
            socket.destroy();
            return;
          }
          // Only the origin may be tunnelled: a group delay against an unreachable
          // url has to fail for proxy members too, otherwise "all members failed"
          // could never be observed with this fixture.
          const target = /^CONNECT\s+\S+?:(\d+)/.exec(head);
          if (target === null || Number(target[1]) !== allowedPort) {
            socket.end('HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
            return;
          }
          socket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
          tunnelled = true;
          continue;
        }
        socket.removeListener('data', onData);
        const respond = () => {
          if (socket.destroyed) {
            return;
          }
          socket.end('HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
        };
        if (delayMs <= 0) {
          respond();
        } else {
          timer = setTimeout(respond, delayMs);
        }
        return;
      }
    };
    socket.on('data', onData);
    socket.on('error', () => {
      // the kernel may drop a connection it no longer needs
    });
    socket.on('close', () => {
      if (timer !== null) {
        clearTimeout(timer);
      }
    });
  });
  return new Promise((resolve, reject) => {
    server.on('error', reject);
    server.listen(0, '127.0.0.1', () => {
      resolve({ port: server.address().port, close: () => server.close() });
    });
  });
}

function loadModel() {
  const f = fixture();
  return f.load('ProxyGroupModel', path.join(ROOT, 'mihomo/app/ets/data'));
}

function writeConfig(ports) {
  fs.rmSync(WORK, { recursive: true, force: true });
  fs.mkdirSync(WORK, { recursive: true });
  const configPath = path.join(WORK, 'config.yaml');
  const yaml = [
    `mixed-port: ${ports.mixed}`,
    'allow-lan: false',
    'mode: rule',
    'log-level: silent',
    'ipv6: false',
    `external-controller: 127.0.0.1:${ports.controller}`,
    `secret: ${SECRET}`,
    'dns:',
    '  enable: false',
    'tun:',
    '  enable: false',
    'proxies:',
    '  - name: fast',
    '    type: direct',
    '  - name: slow',
    '    type: http',
    '    server: 127.0.0.1',
    `    port: ${ports.slow}`,
    '  - name: slower',
    '    type: http',
    '    server: 127.0.0.1',
    `    port: ${ports.slower}`,
    '  - name: dead',
    '    type: http',
    '    server: 127.0.0.1',
    `    port: ${ports.dead}`,
    'proxy-groups:',
    '  - name: manual',
    '    type: select',
    '    proxies: [fast, slow, dead]',
    '  - name: auto',
    '    type: url-test',
    `    url: http://127.0.0.1:${ports.origin}/generate_204`,
    '    interval: 3600',
    '    tolerance: 50',
    '    proxies: [slow, dead, fast]',
    '  - name: alldead',
    '    type: select',
    '    proxies: [dead]',
    'rules:',
    '  - MATCH,DIRECT',
    '',
  ].join('\n');
  fs.writeFileSync(configPath, yaml);
  return configPath;
}

async function api(port, method, urlPath, body) {
  const headers = { Authorization: `Bearer ${SECRET}` };
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
  }
  const res = await fetch(`http://127.0.0.1:${port}${urlPath}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text.length > 0) {
    try {
      json = JSON.parse(text);
    } catch (err) {
      json = null;
    }
  }
  return { status: res.status, text, json };
}

/** Same request, but the CLIENT gives up after `budgetMs` (models the old 3 s budget). */
async function apiWithBudget(port, urlPath, budgetMs) {
  const res = await fetch(`http://127.0.0.1:${port}${urlPath}`, {
    headers: { Authorization: `Bearer ${SECRET}` },
    signal: AbortSignal.timeout(budgetMs),
  });
  return { status: res.status, text: await res.text() };
}

function versionOk(port) {
  return fetch(`http://127.0.0.1:${port}/version`, {
    headers: { Authorization: `Bearer ${SECRET}` },
  }).then(res => res.ok, () => false);
}

async function startKernel(ports) {
  const configPath = writeConfig(ports);
  const proc = spawn(KERNEL, ['-d', path.join(WORK, 'data'), '-f', configPath], { stdio: 'ignore' });
  await waitFor('kernel /version', () => versionOk(ports.controller), KERNEL_WAIT_MS);
  return proc;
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

function delayQuery(url, timeoutMs, extra) {
  return `?timeout=${timeoutMs}&url=${encodeURIComponent(url)}${extra || ''}`;
}

async function main() {
  if (!fs.existsSync(KERNEL)) {
    console.log(`GROUP_DELAY_HOST_FAIL kernel exe missing: ${KERNEL}`);
    process.exit(1);
  }
  let checks = 0;
  const model = loadModel();
  const origin = await startResponder(0);
  const slow = await startConnectProxy(SLOW_MS, origin.port);
  const slower = await startConnectProxy(SLOWER_MS, origin.port);
  const ports = {
    controller: await freePort(),
    mixed: await freePort(),
    dead: await freePort(),
    origin: origin.port,
    slow: slow.port,
    slower: slower.port,
  };
  const testUrl = `http://127.0.0.1:${origin.port}/generate_204`;
  const bogusUrl = `http://127.0.0.1:${ports.dead}/generate_204`;
  let kernel = null;

  try {
    progress(`starting kernel on 127.0.0.1:${ports.controller}`);
    kernel = await startKernel(ports);
    const version = await api(ports.controller, 'GET', '/version');
    assert.equal(version.status, 200);
    assert.match(String(version.json.version), /1\.19\.35/, 'gate runs against the vendored kernel version');
    checks++;

    // --- rows come from /proxies exactly as the page builds them ---
    const proxies = await api(ports.controller, 'GET', '/proxies');
    assert.equal(proxies.status, 200);
    let rows = model.buildProxyGroups(proxies.json.proxies);
    assert.deepEqual(rows.map(r => r.name), ['alldead', 'auto', 'manual'], 'groups only, GLOBAL dropped, name-sorted');
    const manualBefore = rows.find(r => r.name === 'manual');
    assert.deepEqual(manualBefore.nodes, ['fast', 'slow', 'dead']);
    assert.equal(manualBefore.now, 'fast', 'a Selector starts on its first member');
    checks++;

    // --- Selector: query url is used, absent members are timed out ---
    progress('group delay on a Selector');
    const manualDelay = await api(ports.controller, 'GET',
      `/group/manual/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(manualDelay.status, 200, `manual group delay: ${manualDelay.text}`);
    assert.equal(typeof manualDelay.json, 'object');
    assert.ok(!Array.isArray(manualDelay.json), 'the answer is a bare map, not a wrapper');
    assert.ok(Object.hasOwn(manualDelay.json, 'fast'), 'fast answered');
    assert.ok(Object.hasOwn(manualDelay.json, 'slow'), 'slow answered');
    assert.ok(!Object.hasOwn(manualDelay.json, 'dead'), 'a member that failed is absent from the map');
    for (const [name, value] of Object.entries(manualDelay.json)) {
      assert.ok(Number.isInteger(value) && value >= 1, `${name} delay is a positive integer, got ${value}`);
    }
    assert.ok(manualDelay.json.slow >= SLOW_MS - 50, `slow member delay reflects the fixture, got ${manualDelay.json.slow}`);
    rows = model.applyGroupDelays(rows, 'manual', manualDelay.json);
    const manualAfter = rows.find(r => r.name === 'manual');
    assert.equal(manualAfter.nodeDelays.dead, model.DELAY_TIMEOUT_TEXT, 'absent member is shown as timed out');
    assert.equal(manualAfter.nodeDelays.fast, `${manualDelay.json.fast}ms`);
    assert.equal(manualAfter.nodeDelays.slow, `${manualDelay.json.slow}ms`);
    assert.equal(manualAfter.delay, `${manualDelay.json.fast}ms`, 'row delay follows the selected member');
    assert.deepEqual(model.orderedNodes(manualAfter), ['fast', 'slow', 'dead'], 'members sort by measured delay');
    const manualNow = await api(ports.controller, 'GET', '/proxies/manual');
    assert.equal(manualNow.json.now, 'fast', 'a Selector keeps its selection through a group delay');
    checks++;

    // --- Selector against an unreachable url: every member fails -> 504 ---
    progress('group delay with an unreachable url');
    const manualBogus = await api(ports.controller, 'GET',
      `/group/manual/delay${delayQuery(bogusUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(manualBogus.status, 504, `all members failed: ${manualBogus.text}`);
    const none = {};
    const allTimedOut = model.applyGroupDelays(rows, 'manual', none);
    const manualTimedOut = allTimedOut.find(r => r.name === 'manual');
    assert.deepEqual(manualTimedOut.nodeDelays, { fast: model.DELAY_TIMEOUT_TEXT, slow: model.DELAY_TIMEOUT_TEXT, dead: model.DELAY_TIMEOUT_TEXT });
    assert.equal(manualTimedOut.delay, model.DELAY_TIMEOUT_TEXT);
    checks++;

    // --- all-dead group: 504 and the page shows every member timed out ---
    const alldead = await api(ports.controller, 'GET',
      `/group/alldead/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(alldead.status, 504, `alldead group: ${alldead.text}`);
    checks++;

    // --- URLTest group: its own url wins over the query url, and it re-selects ---
    progress('group delay on a URLTest group');
    const autoFirst = await api(ports.controller, 'GET',
      `/group/auto/delay${delayQuery(bogusUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(autoFirst.status, 200,
      `a URLTest group measures its own url, so a bogus query url must not fail it: ${autoFirst.text}`);
    assert.ok(Object.hasOwn(autoFirst.json, 'fast') && Object.hasOwn(autoFirst.json, 'slow'));
    assert.ok(!Object.hasOwn(autoFirst.json, 'dead'));
    rows = model.applyGroupDelays(rows, 'auto', autoFirst.json);
    const pinned = await api(ports.controller, 'PUT', '/proxies/auto', { name: 'slow' });
    assert.equal(pinned.status, 204, `pinning a URLTest member: ${pinned.text}`);
    const autoPinned = await api(ports.controller, 'GET', '/proxies/auto');
    assert.equal(autoPinned.json.now, 'slow', 'a pinned URLTest group reports the pinned member');
    rows = model.applyGroupNow(rows, 'auto', autoPinned.json.now);
    assert.equal(rows.find(r => r.name === 'auto').delay, `${autoFirst.json.slow}ms`);
    const autoSecond = await api(ports.controller, 'GET',
      `/group/auto/delay${delayQuery(bogusUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(autoSecond.status, 200);
    rows = model.applyGroupDelays(rows, 'auto', autoSecond.json);
    const autoAfter = await api(ports.controller, 'GET', '/proxies/auto');
    assert.equal(autoAfter.json.now, 'fast',
      `a group delay re-selects the fastest member, got ${autoAfter.json.now}`);
    rows = model.applyGroupNow(rows, 'auto', autoAfter.json.now);
    const autoRow = rows.find(r => r.name === 'auto');
    assert.equal(autoRow.delay, `${autoSecond.json.fast}ms`, 'row delay follows the kernel re-selection');
    assert.equal(autoRow.nodeDelays.dead, model.DELAY_TIMEOUT_TEXT);
    checks++;

    // --- contract details the page must not get wrong ---
    progress('contract details');
    const notGroup = await api(ports.controller, 'GET',
      `/group/fast/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(notGroup.status, 404, 'a plain proxy is not a group');
    const missing = await api(ports.controller, 'GET',
      `/group/nosuch/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(missing.status, 404, 'an unknown group is 404');
    const noTimeout = await api(ports.controller, 'GET', `/group/manual/delay?url=${encodeURIComponent(testUrl)}`);
    assert.equal(noTimeout.status, 400, 'timeout is mandatory');
    const badTimeout = await api(ports.controller, 'GET',
      `/group/manual/delay?timeout=abc&url=${encodeURIComponent(testUrl)}`);
    assert.equal(badTimeout.status, 400, 'a non-numeric timeout is rejected');
    // The parameter is `expected` (not `expected-status`), and v1.19.35 only uses a
    // mismatch to mark the member's history as not alive (adapter/adapter.go:276):
    // the member is still reported with its measured delay, so a caller must not
    // rely on `expected` to filter a group answer. The page never sends it.
    const wrongExpected = await api(ports.controller, 'GET',
      `/group/manual/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS, '&expected=500')}`);
    assert.equal(wrongExpected.status, 200, `a status mismatch still answers: ${wrongExpected.text}`);
    assert.ok(Object.hasOwn(wrongExpected.json, 'fast'), 'a mismatching member is still in the map');
    const rightExpected = await api(ports.controller, 'GET',
      `/group/manual/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS, '&expected=204')}`);
    assert.equal(rightExpected.status, 200, 'expected=204 matches the fixture');
    checks++;

    // --- single member delay ---
    progress('single member delay');
    const slowDelay = await api(ports.controller, 'GET',
      `/proxies/slow/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(slowDelay.status, 200, slowDelay.text);
    assert.ok(slowDelay.json.delay >= SLOW_MS - 50, `slow member delay, got ${slowDelay.json.delay}`);
    const deadDelay = await api(ports.controller, 'GET',
      `/proxies/dead/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS)}`);
    assert.equal(deadDelay.status, 503, `a refused member is 503, not 504: ${deadDelay.text}`);
    assert.match(deadDelay.text, /error occurred in the delay test/);
    rows = model.setRowDelay(rows, 'manual', model.DELAY_TIMEOUT_TEXT);
    assert.equal(rows.find(r => r.name === 'manual').delay, model.DELAY_TIMEOUT_TEXT);
    checks++;

    // --- client budget: the kernel timeout, not the client, decides ---
    progress('client budget against a 4 s member');
    const slowerPath = `/proxies/slower/delay${delayQuery(testUrl, KERNEL_TIMEOUT_MS)}`;
    const patient = await apiWithBudget(ports.controller, slowerPath, KERNEL_TIMEOUT_MS + 2000);
    assert.equal(patient.status, 200, `a 4 s member must succeed with the page budget: ${patient.text}`);
    const patientDelay = JSON.parse(patient.text).delay;
    assert.ok(patientDelay >= SLOWER_MS - 200, `delay reflects the 4 s fixture, got ${patientDelay}`);
    let aborted = false;
    try {
      await apiWithBudget(ports.controller, slowerPath, 3000);
    } catch (err) {
      aborted = true;
      assert.match(String(err && err.name ? err.name : err), /Timeout|Abort/i);
    }
    assert.equal(aborted, true, 'the old 3 s client budget aborted a reachable member (the regression)');
    const kernelShort = await api(ports.controller, 'GET',
      `/proxies/slower/delay${delayQuery(testUrl, 1000)}`);
    assert.equal(kernelShort.status, 504, 'the kernel-side timeout still governs');
    rows = model.setNodeDelay(rows, 'manual', 'slow', `${slowDelay.json.delay}ms`);
    assert.equal(rows.find(r => r.name === 'manual').nodeDelays.slow, `${slowDelay.json.delay}ms`);
    checks++;

    console.log(`GROUP_DELAY_HOST_OK checks=${checks} controller=${ports.controller} ` +
      `manual=${JSON.stringify(manualDelay.json)} autoNow=${autoAfter.json.now} slower=${patientDelay}`);
  } catch (err) {
    console.log(`GROUP_DELAY_HOST_FAIL ${err && err.message ? err.message : err}`);
    process.exitCode = 1;
  } finally {
    await stopKernel(kernel);
    origin.close();
    slow.close();
    slower.close();
    process.exit(process.exitCode || 0);
  }
}

main();
