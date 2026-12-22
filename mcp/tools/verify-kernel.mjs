/**
 * Host-side integration check: real mihomo kernel (fixed v1.19.35) <->
 * Aquascope MCP server (stdio JSON-RPC).
 *
 * It is NOT part of ci_native.ps1 (it needs a Windows kernel build and local
 * loopback ports). Run it after:
 *   1. building mihomo.exe  (go build -trimpath -o build/tmp/mcp-kernel/mihomo.exe .)
 *   2. `npm run build` inside mcp/
 *
 * Env overrides: KERNEL_EXE, WORK_DIR, CONTROLLER_PORT, DELAY_URL.
 */
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { createServer as createTcpServer } from 'node:net';
import { mkdirSync, writeFileSync, rmSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const mcpRoot = join(here, '..');
const repoRoot = join(mcpRoot, '..');
const workDir = process.env.WORK_DIR ?? join(repoRoot, 'build', 'tmp', 'mcp-kernel');
const kernelExe = process.env.KERNEL_EXE ?? join(workDir, 'mihomo.exe');
const requestedPort = process.env.CONTROLLER_PORT ? Number(process.env.CONTROLLER_PORT) : 0;
const secret = 'mcp-verify-secret';
let port = requestedPort;
let controllerUrl = `http://127.0.0.1:${port}`;
const delayUrl = process.env.DELAY_URL ?? 'https://registry.npmmirror.com';

const results = [];
function record(name, ok, detail) {
  results.push({ name, status: ok ? 'PASS' : 'FAIL', detail });
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${detail ? `: ${detail}` : ''}`);
}
function warn(name, detail) {
  results.push({ name, status: 'WARN', detail });
  console.log(`WARN ${name}: ${detail}`);
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function freePort() {
  if (port !== 0) return port;
  return new Promise((resolve, reject) => {
    const probe = createTcpServer();
    probe.once('error', reject);
    probe.listen(0, '127.0.0.1', () => {
      const address = probe.address();
      const chosen = typeof address === 'object' && address ? address.port : 0;
      probe.close(() => resolve(chosen));
    });
  });
}

async function controllerGet(path) {
  const res = await fetch(`${controllerUrl}${path}`, { headers: { Authorization: `Bearer ${secret}` } });
  const text = await res.text();
  return { status: res.status, json: text ? JSON.parse(text) : null };
}

function writeProvider(proxies) {
  const lines = ['proxies:'];
  for (const name of proxies) {
    lines.push(`  - {name: "${name}", type: socks5, server: 127.0.0.1, port: 9, udp: false}`);
  }
  writeFileSync(join(workDir, 'provider.yaml'), `${lines.join('\n')}\n`, 'utf8');
}

function writeConfig() {
  const yaml = [
    'mixed-port: 0',
    'allow-lan: false',
    `external-controller: 127.0.0.1:${port}`,
    `secret: ${secret}`,
    'mode: rule',
    'log-level: warning',
    'proxies:',
    '  - {name: "LocalSocks", type: socks5, server: 127.0.0.1, port: 9, udp: false}',
    'proxy-groups:',
    '  - {name: "Proxy", type: select, proxies: ["DIRECT", "REJECT"]}',
    'proxy-providers:',
    '  localprovider:',
    '    type: file',
    '    path: ./provider.yaml',
    '  badprovider:',
    '    type: http',
    '    url: http://127.0.0.1:9/never',
    '    interval: 3600',
    'rules:',
    '  - MATCH,DIRECT',
    ''
  ].join('\n');
  writeFileSync(join(workDir, 'config.yaml'), yaml, 'utf8');
}

async function waitFor(fn, timeoutMs, what) {
  const deadline = Date.now() + timeoutMs;
  let lastError = '';
  while (Date.now() < deadline) {
    try {
      const value = await fn();
      if (value) return value;
    } catch (error) {
      lastError = String(error && error.message ? error.message : error);
    }
    await sleep(200);
  }
  throw new Error(`timeout waiting for ${what}${lastError ? `: ${lastError}` : ''}`);
}

function startMcp() {
  const child = spawn(process.execPath, ['dist/index.js'], {
    cwd: mcpRoot,
    env: {
      ...process.env,
      AQUASCOPE_CONTROLLER_URL: controllerUrl,
      AQUASCOPE_CONTROLLER_SECRET: secret
    },
    stdio: ['pipe', 'pipe', 'pipe']
  });
  const pending = new Map();
  let buffer = '';
  let nextId = 1;
  let protocolError = '';
  child.stdout.setEncoding('utf8');
  child.stdout.on('data', (chunk) => {
    buffer += chunk;
    let index = buffer.indexOf('\n');
    while (index >= 0) {
      const line = buffer.slice(0, index).trim();
      buffer = buffer.slice(index + 1);
      index = buffer.indexOf('\n');
      if (line.length === 0) continue;
      let message;
      try {
        message = JSON.parse(line);
      } catch {
        protocolError = `non-JSON stdout line: ${line.slice(0, 120)}`;
        continue;
      }
      if (typeof message.id === 'number' && pending.has(message.id)) {
        const waiter = pending.get(message.id);
        pending.delete(message.id);
        waiter(message);
      }
    }
  });
  child.stderr.setEncoding('utf8');
  child.stderr.on('data', (chunk) => process.stderr.write(chunk));
  const rpc = (method, params, timeoutMs = 20000) =>
    new Promise((resolve, reject) => {
      const id = nextId++;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error(`rpc timeout: ${method}`));
      }, timeoutMs);
      pending.set(id, (message) => {
        clearTimeout(timer);
        if (message.error) reject(new Error(`rpc error: ${message.error.message}`));
        else resolve(message.result);
      });
      child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`);
    });
  const notify = (method, params) => child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', method, params })}\n`);
  return { child, rpc, notify, protocolError: () => protocolError };
}

function parseToolText(result) {
  const first = Array.isArray(result.content) ? result.content[0] : undefined;
  return first && typeof first.text === 'string' ? first.text : '';
}

async function callTool(mcp, name, args) {
  const result = await mcp.rpc('tools/call', { name, arguments: args ?? {} });
  return { isError: result.isError === true, text: parseToolText(result), result };
}

async function main() {
  if (!existsSync(kernelExe)) throw new Error(`kernel executable missing: ${kernelExe} (build it first)`);
  if (!existsSync(join(mcpRoot, 'dist', 'index.js'))) throw new Error('mcp/dist missing; run npm run build in mcp/');
  mkdirSync(workDir, { recursive: true });
  port = await freePort();
  controllerUrl = `http://127.0.0.1:${port}`;
  writeConfig();
  writeProvider(['ProvA']);

  const kernel = spawn(kernelExe, ['-d', workDir, '-f', 'config.yaml'], { cwd: workDir, stdio: 'ignore' });
  let mcp;
  const checks = [];
  try {
    const version = await waitFor(async () => {
      try {
        const res = await controllerGet('/version');
        return res.status === 200 ? res.json : null;
      } catch {
        return null;
      }
    }, 15000, 'kernel controller');
    record('kernel ready', true, String(version.Version ?? version.version ?? 'unknown'));

    mcp = startMcp();
    await mcp.rpc('initialize', {
      protocolVersion: '2025-06-18',
      capabilities: {},
      clientInfo: { name: 'verify-kernel', version: '0.0.1' }
    });
    mcp.notify('notifications/initialized');
    const tools = await mcp.rpc('tools/list', {});
    const names = tools.tools.map((tool) => tool.name).sort();
    record('tools/list', names.length === 14, names.join(','));

    const ver = await callTool(mcp, 'get_version');
    const verJson = ver.isError ? null : JSON.parse(ver.text);
    record('get_version', !ver.isError && /^v?1\.19\.35/.test(verJson.kernel), verJson ? verJson.kernel : ver.text);

    const listed = await callTool(mcp, 'list_proxies');
    const listedJson = listed.isError ? null : JSON.parse(listed.text);
    const group = listedJson && listedJson.groups.find((entry) => entry.name === 'Proxy');
    record(
      'list_proxies',
      Boolean(group && group.members.some((member) => member.name === 'DIRECT') && group.members.some((member) => member.name === 'REJECT')),
      group ? `members=${group.members.map((member) => member.name).join('/')} now=${group.now}` : listed.text
    );

    const switched = await callTool(mcp, 'select_proxy', { group: 'Proxy', name: 'REJECT' });
    const afterSelect = await controllerGet('/proxies/Proxy');
    record(
      'select_proxy REJECT',
      !switched.isError && afterSelect.json.now === 'REJECT' && JSON.parse(switched.text).applied === true,
      `controller now=${afterSelect.json.now}`
    );
    const back = await callTool(mcp, 'select_proxy', { group: 'Proxy', name: 'DIRECT' });
    const afterBack = await controllerGet('/proxies/Proxy');
    record('select_proxy DIRECT (restore)', !back.isError && afterBack.json.now === 'DIRECT', `controller now=${afterBack.json.now}`);

    const bad = await callTool(mcp, 'select_proxy', { group: 'Proxy', name: 'NoSuchNode' });
    record('select_proxy invalid member', bad.isError && bad.text.includes('valid members'), bad.text.slice(0, 160));

    const delay = await callTool(mcp, 'test_delay', { name: 'DIRECT', url: delayUrl, timeoutMs: 8000 });
    const delayJson = delay.isError ? null : JSON.parse(delay.text);
    if (delayJson && delayJson.delay > 0) record('test_delay DIRECT', true, `delay=${delayJson.delay}ms url=${delayUrl}`);
    else warn('test_delay DIRECT', `delay=${delayJson ? delayJson.delay : 'n/a'} (egress may be blocked); url=${delayUrl}`);

    const groupDelay = await callTool(mcp, 'test_group_delay', { group: 'Proxy', url: delayUrl, timeoutMs: 8000 });
    const groupDelayJson = groupDelay.isError ? null : JSON.parse(groupDelay.text);
    record(
      'test_group_delay Proxy',
      Boolean(groupDelayJson && groupDelayJson.results.length >= 1 && groupDelayJson.results.some((entry) => entry.name === 'DIRECT')),
      groupDelayJson
        ? `${groupDelayJson.results.map((entry) => `${entry.name}=${entry.delay}`).join(',')} (kernel skips untestable members such as REJECT)`
        : groupDelay.text
    );

    const firstUpdate = await callTool(mcp, 'update_subscription', { name: 'localprovider' });
    const providerOne = await controllerGet('/providers/proxies/localprovider');
    const namesOne = providerOne.json.proxies.map((proxy) => proxy.name);
    record(
      'update_subscription localprovider #1',
      !firstUpdate.isError && providerOne.status === 200 && namesOne.length === 1 && namesOne[0] === 'ProvA',
      `provider proxies=${namesOne.join('/')}`
    );

    writeProvider(['ProvA', 'ProvB']);
    const secondUpdate = await callTool(mcp, 'update_subscription', { name: 'localprovider' });
    const providerTwo = await controllerGet('/providers/proxies/localprovider');
    const namesTwo = providerTwo.json.proxies.map((proxy) => proxy.name);
    record(
      'update_subscription localprovider #2 (reload)',
      !secondUpdate.isError && providerTwo.status === 200 && namesTwo.length === 2 && namesTwo.includes('ProvB'),
      `provider proxies=${namesTwo.join('/')}`
    );

    const missing = await callTool(mcp, 'update_subscription', { name: 'nosuchprovider' });
    record('update_subscription unknown name', missing.isError && /controller 40[04]/.test(missing.text), missing.text.slice(0, 160));

    const recent = await callTool(mcp, 'get_recent_connections', { limit: 3 });
    const recentJson = recent.isError ? null : JSON.parse(recent.text);
    record('get_recent_connections', Boolean(recentJson && Array.isArray(recentJson.connections) && recentJson.returned <= 3), recentJson ? `returned=${recentJson.returned} total=${recentJson.total}` : recent.text);

    const traffic = await callTool(mcp, 'get_traffic');
    const trafficJson = traffic.isError ? null : JSON.parse(traffic.text);
    record('get_traffic', Boolean(trafficJson && typeof trafficJson.uploadTotal === 'number' && typeof trafficJson.downloadTotal === 'number'), trafficJson ? `upload=${trafficJson.uploadTotal} download=${trafficJson.downloadTotal}` : traffic.text);

    record('stdout protocol purity', mcp.protocolError() === '', mcp.protocolError());
  } finally {
    if (mcp) mcp.child.kill();
    kernel.kill();
    await sleep(300);
  }

  const failed = results.filter((entry) => entry.status === 'FAIL');
  const warned = results.filter((entry) => entry.status === 'WARN');
  console.log(`\nRESULT ${failed.length === 0 ? 'PASS' : 'FAIL'}: ${results.length - failed.length - warned.length} pass, ${warned.length} warn, ${failed.length} fail`);
  if (failed.length > 0) {
    console.error('failed checks:', failed.map((entry) => entry.name).join(', '));
    process.exitCode = 1;
  }
}

main().catch((error) => {
  console.error('verify-kernel failed:', error);
  process.exitCode = 1;
});
