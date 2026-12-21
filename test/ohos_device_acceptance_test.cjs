'use strict';
// Exercises the device acceptance entry point without a phone: a stub hdc and a
// local fake MCP/proxy server model the authorized-device contract. This proves
// selection, redaction, exit codes and that cleanup runs even when a check
// fails; it never claims a real device passed.
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { spawn } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const tool = path.join(root, 'tool/device_acceptance.py');
const work = path.join(root, 'build/device-test/tests');
const captureRoot = path.join(root, 'build/tmp');
const token = 'a'.repeat(48);
const uuids = ['5.1', '5.2', '5.3', '5.4', '5.5', '5.6', '5.7', '5.10', '5.13', '5.14', '5.16'];
let spawnCounter = 0;

function run(args) {
  return new Promise((resolve) => {
    // Capture through files instead of pipes: confined Windows runners block
    // named-pipe stdio for grandchildren (spawn EPERM), while file handles work.
    fs.mkdirSync(captureRoot, { recursive: true });
    const stamp = `${process.pid}-${spawnCounter++}`;
    const stdoutFile = path.join(captureRoot, `device-acceptance-${stamp}.out`);
    const stderrFile = path.join(captureRoot, `device-acceptance-${stamp}.err`);
    const stdoutFd = fs.openSync(stdoutFile, 'w');
    const stderrFd = fs.openSync(stderrFile, 'w');
    const child = spawn(process.env.PYTHON || 'python', [tool, ...args], {
      cwd: root,
      stdio: ['ignore', stdoutFd, stderrFd],
    });
    let settled = false;
    const finish = (result) => {
      if (settled) return;
      settled = true;
      try { fs.closeSync(stdoutFd); } catch (_) {}
      try { fs.closeSync(stderrFd); } catch (_) {}
      const read = (file) => { try { return fs.readFileSync(file, 'utf8'); } catch (_) { return ''; } };
      const stdout = read(stdoutFile);
      const stderr = read(stderrFile);
      try { fs.unlinkSync(stdoutFile); } catch (_) {}
      try { fs.unlinkSync(stderrFile); } catch (_) {}
      resolve({ ...result, stdout, stderr });
    };
    child.on('error', (error) => finish({ status: -1, error }));
    child.on('close', (status) => finish({ status }));
  });
}

function report(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function listen(server) {
  return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server.address().port)));
}

function close(server) {
  return new Promise((resolve) => server.close(resolve));
}

function rpc(id, result) {
  return JSON.stringify({ jsonrpc: '2.0', id, result });
}

function textResult(payload, isError) {
  return { content: [{ type: 'text', text: typeof payload === 'string' ? payload : JSON.stringify(payload) }],
    isError: Boolean(isError) };
}

function mcpServer(state) {
  const rules = [];
  const server = http.createServer((request, response) => {
    const chunks = [];
    request.on('data', (chunk) => chunks.push(chunk));
    request.on('end', () => {
      if (request.headers.authorization !== 'Bearer ' + token) {
        response.writeHead(401).end('{}');
        return;
      }
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
      const reply = (result) => {
        response.writeHead(200, { 'Content-Type': 'application/json' })
          .end(rpc(body.id, result));
      };
      if (body.method === 'tools/list') {
        const tools = Array.from({ length: 51 }, (_, index) => ({
          name: 'tool_' + index, confirmationRequired: index < 14,
        }));
        reply({ tools });
        return;
      }
      const name = body.params && body.params.name;
      const args = (body.params && body.params.arguments) || {};
      state.calls.push(name);
      if ((name === 'send_request' || name === 'clear_session') && args.confirm !== true) {
        reply(textResult('confirmation_required', true));
      } else if (name === 'get_flow_body') {
        reply(textResult('raw_content_redacted', true));
      } else if (name === 'list_rules') {
        reply(textResult({ mapLocal: { enabled: true, rules: rules.slice() } }));
      } else if (name === 'create_map_local') {
        rules.push({ url: args.url });
        state.createdRule = args.url;
        reply(textResult({ created: true, index: rules.length - 1, url: args.url }));
      } else if (name === 'search_flows') {
        const hits = state.createdRule
          ? [{ recordId: 1, method: 'GET', url: state.createdRule, status: 209 }] : [];
        reply(textResult({ hits, total: hits.length }));
      } else if (name === 'remove_map_rule') {
        const removed = rules.splice(args.index, 1);
        state.removedRules += removed.length;
        reply(textResult({ removed: removed.length === 1, index: args.index }));
      } else {
        reply(textResult({ ok: true }));
      }
    });
  });
  return server;
}

function proxyServer(statusCode, body) {
  return http.createServer((request, response) => {
    response.writeHead(statusCode, { 'Content-Type': 'text/plain', Connection: 'close' }).end(body);
  });
}

function stubHdc() {
  fs.mkdirSync(work, { recursive: true });
  const file = path.join(work, 'hdc-stub.cmd');
  fs.writeFileSync(file, [
    '@echo off',
    'if "%~1"=="list" ( echo stub-device & exit /b 0 )',
    'if "%~1"=="fport" exit /b 0',
    'if "%~1"=="shell" (',
    '  if "%~5"=="data/storage/el2/base/files/ui_config.json" (',
    '    echo {"nativeMcp":{"token":"' + token + '"}}',
    '    exit /b 0',
    '  )',
    '  if "%~5"=="data/storage/el2/base/files/mcp-audit.jsonl" (',
    '    echo {"tool":"get_proxy_status","ok":true}',
    '    exit /b 0',
    '  )',
    ')',
    'exit /b 1',
    '',
  ].join('\r\n'), 'utf8');
  return file;
}

async function withDevice(state, proxyStatus, body, scenario) {
  const mcp = mcpServer(state);
  const proxy = proxyServer(proxyStatus, body);
  const mcpPort = await listen(mcp);
  const proxyPort = await listen(proxy);
  try {
    return await scenario({ mcpPort, proxyPort });
  } finally {
    await close(proxy);
    await close(mcp);
  }
}

test('acceptance cases and dry-run evidence are complete without a device', async () => {
  const listed = await run(['--list']);
  assert.equal(listed.status, 0, listed.stderr);
  assert.deepEqual(listed.stdout.trim().split(/\r?\n/).map((line) => line.split('\t')[0]), uuids);

  const out = path.join(work, 'dryrun.json');
  fs.rmSync(out, { force: true });
  const result = await run(['--dry-run', '--only', '5.4,5.14', '--out', out]);
  assert.equal(result.status, 2, 'incomplete evidence must not exit 0');
  const data = report(out);
  assert.deepEqual(data.summary, { blocked: 2 });
  assert.equal(data.device.available, false);
  assert.equal(data.hostOnly, true);
  for (const row of data.results) {
    assert.equal(row.status, 'blocked');
    assert.equal(row.cleanup.attempted, false);
    assert.ok(row.cleanup.plan.length > 0);
  }
  assert.match(data.auditUnverifiedPolicy, /unchanged/);
});

test('manual records are validated and recursively redacted', async () => {
  fs.mkdirSync(work, { recursive: true });
  const manual = path.join(work, 'manual.json');
  fs.writeFileSync(manual, JSON.stringify({ results: [{
    id: '5.3', status: 'pass', reason: 'Authorization: Bearer deadbeef',
    observations: [{ check: 'ok', body: 'SECRETBODY', private_key: '-----BEGIN PRIVATE KEY-----' }],
  }] }), 'utf8');
  const out = path.join(work, 'manual-report.json');
  const result = await run(['--dry-run', '--only', '5.3', '--manual', manual, '--out', out]);
  assert.equal(result.status, 0, result.stderr);
  const text = fs.readFileSync(out, 'utf8');
  assert.ok(!text.includes('deadbeef'), 'bearer token must not enter evidence');
  assert.ok(!text.includes('SECRETBODY'), 'body values must not enter evidence');
  assert.ok(!text.includes('BEGIN PRIVATE KEY'), 'key material must not enter evidence');

  const bad = path.join(work, 'bad-manual.json');
  fs.writeFileSync(bad, JSON.stringify({ results: [{ id: '5.5', status: 'maybe' }] }), 'utf8');
  const rejected = await run(['--dry-run', '--only', '5.5', '--manual', bad, '--out', path.join(work, 'bad.json')]);
  assert.equal(rejected.status, 2);
  assert.match(rejected.stderr, /invalid manual status/);
});

test('missing hdc is blocked, never a product failure', async () => {
  const out = path.join(work, 'no-hdc.json');
  const result = await run(['--hdc', path.join(work, 'does-not-exist.exe'), '--only', '5.4', '--out', out]);
  assert.equal(result.status, 2, result.stderr);
  const data = report(out);
  assert.equal(data.results[0].status, 'blocked');
  assert.match(data.results[0].reason, /hdc not found/);
});

test('retired embedded MCP case reports blocked without contacting the legacy service', async () => {
  const out = path.join(work, 'mcp-boundary.json');
  const result = await run(['--hdc', stubHdc(), '--bundle', 'com.test.stub',
    '--automated', '--only', '5.14', '--mcp-port', '1', '--out', out]);
  // blocked is evidence-incomplete, not a product failure.
  assert.equal(result.status, 2, result.stderr);
  const row = report(out).results[0];
  assert.equal(row.status, 'blocked');
  assert.match(row.reason, /retired/);
  assert.equal(row.observations[0].check, 'mcp_surface_retired');
  assert.equal(row.observations[0].tools, 8);
  assert.equal(row.observations[0].transport, 'stdio');
  assert.equal(row.cleanup.attempted, false);
});

test('map-local rule is removed even when the response assertion fails', () => withDevice(
  { calls: [], removedRules: 0, createdRule: '' }, 500, 'unexpected', async ({ mcpPort, proxyPort }) => {
    const out = path.join(work, 'map-local-failure.json');
    const result = await run(['--hdc', stubHdc(), '--bundle', 'com.test.stub', '--automated',
      '--only', '5.4', '--mcp-port', String(mcpPort), '--proxy-port', String(proxyPort), '--out', out]);
    assert.equal(result.status, 1, result.stderr);
    const row = report(out).results[0];
    assert.equal(row.status, 'fail');
    const cleanup = row.observations.find((item) => item.check === 'cleanup');
    assert.equal(cleanup.attempted, true);
    assert.equal(cleanup.ok, true);
    assert.equal(cleanup.rules, 0);
    assert.equal(cleanup.enabledRestored, true);
    assert.equal(row.cleanup.forwards.ok, true);
  }));
