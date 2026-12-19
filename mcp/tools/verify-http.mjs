/**
 * Host-side smoke test for the optional Streamable HTTP MCP transport.
 *
 * Verifies: loopback binding, missing Origin accepted (CLI clients), unknown
 * Origin -> 403, allowed Origin -> 200, stateless calls without a session.
 *
 * Requires `npm run build` first; not part of ci_native.ps1 (needs npm deps).
 */
import { spawn } from 'node:child_process';
import { createServer as createTcpServer, connect } from 'node:net';
import { networkInterfaces } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const mcpRoot = join(here, '..');
const results = [];
const record = (name, ok, detail) => {
  results.push({ name, ok });
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${detail ? `: ${detail}` : ''}`);
};
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function freePort() {
  return new Promise((resolve, reject) => {
    const probe = createTcpServer();
    probe.once('error', reject);
    probe.listen(0, '127.0.0.1', () => {
      const address = probe.address();
      probe.close(() => resolve(address.port));
    });
  });
}

async function main() {
  const port = await freePort();
  const child = spawn(process.execPath, ['dist/index.js'], {
    cwd: mcpRoot,
    env: {
      ...process.env,
      AQUASCOPE_CONTROLLER_URL: 'http://127.0.0.1:9',
      AQUASCOPE_CONTROLLER_SECRET: 'smoke-secret',
      AQUASCOPE_MCP_HTTP: '1',
      AQUASCOPE_MCP_HTTP_PORT: String(port),
      AQUASCOPE_MCP_ALLOWED_ORIGINS: 'https://desktop.example'
    },
    stdio: ['ignore', 'inherit', 'inherit']
  });
  const base = `http://127.0.0.1:${port}`;

  async function waitForHealth() {
    const deadline = Date.now() + 15000;
    while (Date.now() < deadline) {
      try {
        const res = await fetch(`${base}/health`);
        if (res.status === 200) return true;
      } catch {
        /* retry */
      }
      await sleep(150);
    }
    return false;
  }

  async function rpc(method, params, id, origin) {
    const headers = {
      'Content-Type': 'application/json',
      Accept: 'application/json, text/event-stream'
    };
    if (origin) headers.Origin = origin;
    const body = JSON.stringify({ jsonrpc: '2.0', id, method, params });
    const res = await fetch(`${base}/mcp`, { method: 'POST', headers, body });
    const text = await res.text();
    let json = null;
    try {
      json = JSON.parse(text);
    } catch {
      /* SSE frame */
      const line = text.split('\n').find((entry) => entry.startsWith('data: '));
      if (line) json = JSON.parse(line.slice(6));
    }
    return { status: res.status, json, text };
  }

  try {
    record('http transport starts on loopback', await waitForHealth(), `port ${port}`);

    const init = await rpc(
      'initialize',
      { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'verify-http', version: '0' } },
      1
    );
    record('initialize without Origin', init.status === 200 && init.json?.result?.serverInfo?.name === 'aquascope-mcp', init.text.slice(0, 100));

    const toolList = await rpc('tools/list', {}, 2);
    record('tools/list stateless (no session id)', toolList.status === 200 && toolList.json?.result?.tools?.length === 8, `${toolList.json?.result?.tools?.length ?? 0} tools`);

    const foreign = await rpc('tools/list', {}, 3, 'https://evil.example');
    record('foreign Origin -> 403', foreign.status === 403 && /origin/.test(foreign.text), foreign.text.slice(0, 120));

    const allowed = await rpc('tools/list', {}, 4, 'https://desktop.example');
    record('allowed Origin -> 200', allowed.status === 200 && allowed.json?.result?.tools?.length === 8, `status ${allowed.status}`);

    const second = await rpc('tools/list', {}, 5);
    record('second stateless call consistent', second.status === 200 && second.json?.result?.tools?.length === 8, '');

    const lan = Object.values(networkInterfaces())
      .flat()
      .find((entry) => entry && entry.family === 'IPv4' && !entry.internal);
    if (lan) {
      const refused = await new Promise((resolve) => {
        const socket = connect({ host: lan.address, port, timeout: 1500 });
        socket.once('connect', () => {
          socket.destroy();
          resolve(false);
        });
        socket.once('error', () => resolve(true));
        socket.once('timeout', () => {
          socket.destroy();
          resolve(true);
        });
      });
      record('not reachable on LAN address', refused, `${lan.address}:${port} refused/timeout`);
    } else {
      console.log('SKIP not reachable on LAN address: no non-loopback IPv4 interface');
    }
  } finally {
    child.kill();
    await sleep(200);
  }

  const failed = results.filter((entry) => !entry.ok);
  console.log(`\nRESULT ${failed.length === 0 ? 'PASS' : 'FAIL'}: ${results.length - failed.length} pass, ${failed.length} fail`);
  if (failed.length > 0) process.exitCode = 1;
}

main().catch((error) => {
  console.error('verify-http failed:', error);
  process.exitCode = 1;
});
