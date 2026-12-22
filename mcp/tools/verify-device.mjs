/**
 * Device-side MCP check: Aquascope MCP server (stdio JSON-RPC) -> controller that
 * reaches the on-device kernel through `hdc fport`.
 *
 * Unlike verify-kernel.mjs this script starts nothing: the kernel is already
 * running on the device (VPN started in the app) and the port forward is set up
 * by the caller (`90-mcp-device.ps1`). Env:
 *
 *   MCP_CONTROLLER_URL   e.g. http://127.0.0.1:19090 (required)
 *   MCP_SECRET           controller secret (required, never printed)
 *   MCP_EVIDENCE_DIR     optional; writes result-mcp-tools.json there
 *   MCP_SUBSCRIPTION     optional provider name to exercise update_subscription
 *   MCP_DELAY_URL        optional delay-test URL (https only)
 *
 * It also runs on the host against any loopback controller (self-test mode).
 */
import { spawn } from 'node:child_process';
import { mkdirSync, writeFileSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const mcpRoot = join(here, '..');
const controllerUrl = (process.env.MCP_CONTROLLER_URL ?? '').trim();
const mitmAdminUrl = (process.env.MCP_MITM_ADMIN_URL ?? '').trim();
const secret = (process.env.MCP_SECRET ?? '').trim();
const evidenceDir = (process.env.MCP_EVIDENCE_DIR ?? '').trim();
const subscription = (process.env.MCP_SUBSCRIPTION ?? '').trim();
const delayUrl = (process.env.MCP_DELAY_URL ?? 'https://registry.npmmirror.com').trim();

const results = [];
function record(name, ok, detail) {
  results.push({ name, status: ok ? 'PASS' : 'FAIL', detail: detail ?? '' });
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${detail ? `: ${detail}` : ''}`);
}
function warn(name, detail) {
  results.push({ name, status: 'WARN', detail: detail ?? '' });
  console.log(`WARN ${name}: ${detail ?? ''}`);
}
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function controllerGet(path) {
  const res = await fetch(`${controllerUrl}${path}`, { headers: { Authorization: `Bearer ${secret}` } });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = null;
  }
  return { status: res.status, text, json };
}

function startMcp() {
  const env = {
    ...process.env,
    AQUASCOPE_CONTROLLER_URL: controllerUrl,
    AQUASCOPE_CONTROLLER_SECRET: secret
  };
  if (mitmAdminUrl) {
    env.AQUASCOPE_MITM_ADMIN_URL = mitmAdminUrl;
  }
  const child = spawn(process.execPath, ['dist/index.js'], {
    cwd: mcpRoot,
    env,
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
  const rpc = (method, params, timeoutMs = 30000) =>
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

function toolText(result) {
  const first = Array.isArray(result.content) ? result.content[0] : undefined;
  return first && typeof first.text === 'string' ? first.text : '';
}

async function callTool(mcp, name, args) {
  const result = await mcp.rpc('tools/call', { name, arguments: args ?? {} });
  return { isError: result.isError === true, text: toolText(result) };
}

async function main() {
  if (!controllerUrl) throw new Error('MCP_CONTROLLER_URL is empty');
  if (!secret) throw new Error('MCP_SECRET is empty');
  if (!existsSync(join(mcpRoot, 'dist', 'index.js'))) throw new Error('mcp/dist missing; run npm run build in mcp/');

  const version = await controllerGet('/version');
  if (version.status !== 200 || !version.json) throw new Error(`controller unreachable at ${controllerUrl}: HTTP ${version.status}`);

  const mcp = startMcp();
  try {
    await mcp.rpc('initialize', {
      protocolVersion: '2025-06-18',
      capabilities: {},
      clientInfo: { name: 'verify-device', version: '0.0.1' }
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
    const groups = listedJson && Array.isArray(listedJson.groups) ? listedJson.groups : [];
    record('list_proxies', groups.length > 0, `groups=${groups.length}`);
    record('list_proxies redaction', !listed.text.includes(secret), 'secret not present in tool output');

    const selector = groups.find((group) => group.type === 'Selector' || group.type === 'Select' || group.type === 'select');
    if (selector) {
      const candidate = selector.members.find((member) => member.name !== selector.now) ?? selector.members[0];
      if (candidate) {
        const switched = await callTool(mcp, 'select_proxy', { group: selector.name, name: candidate.name });
        const after = await controllerGet(`/proxies/${encodeURIComponent(selector.name)}`);
        const applied = !switched.isError && after.json && after.json.now === candidate.name;
        record(`select_proxy ${selector.name}`, Boolean(applied), `now=${after.json ? after.json.now : '?'}`);
        if (applied) {
          await callTool(mcp, 'select_proxy', { group: selector.name, name: selector.now });
          const restored = await controllerGet(`/proxies/${encodeURIComponent(selector.name)}`);
          record('select_proxy restore', Boolean(restored.json && restored.json.now === selector.now), `now=${restored.json ? restored.json.now : '?'}`);
        }
      } else {
        warn('select_proxy', 'selector group has no members');
      }
    } else {
      warn('select_proxy', 'no selector group in this config');
    }

    const delay = await callTool(mcp, 'test_delay', { name: 'DIRECT', url: delayUrl, timeoutMs: 8000 });
    const delayJson = delay.isError ? null : JSON.parse(delay.text);
    if (delayJson && delayJson.delay > 0) record('test_delay DIRECT', true, `delay=${delayJson.delay}ms`);
    else warn('test_delay DIRECT', `delay=${delayJson ? delayJson.delay : 'n/a'} (egress may be blocked)`);

    const firstGroup = groups.find((group) => group.members.length >= 1);
    if (firstGroup) {
      const groupDelay = await callTool(mcp, 'test_group_delay', { group: firstGroup.name, url: delayUrl, timeoutMs: 8000 });
      const groupDelayJson = groupDelay.isError ? null : JSON.parse(groupDelay.text);
      record('test_group_delay', Boolean(groupDelayJson && Array.isArray(groupDelayJson.results) && groupDelayJson.results.length >= 1), firstGroup.name);
    } else {
      warn('test_group_delay', 'no proxy group');
    }

    if (subscription) {
      const updated = await callTool(mcp, 'update_subscription', { name: subscription });
      record('update_subscription', !updated.isError, updated.isError ? updated.text.slice(0, 160) : subscription);
    } else {
      warn('update_subscription', 'MCP_SUBSCRIPTION not set (skips a real provider refetch)');
    }

    const recent = await callTool(mcp, 'get_recent_connections', { limit: 3 });
    const recentJson = recent.isError ? null : JSON.parse(recent.text);
    record(
      'get_recent_connections',
      Boolean(recentJson && Array.isArray(recentJson.connections) && recentJson.returned <= 3),
      recentJson ? `returned=${recentJson.returned} total=${recentJson.total}` : recent.text
    );

    const traffic = await callTool(mcp, 'get_traffic');
    const trafficJson = traffic.isError ? null : JSON.parse(traffic.text);
    record(
      'get_traffic',
      Boolean(trafficJson && typeof trafficJson.uploadTotal === 'number' && typeof trafficJson.downloadTotal === 'number'),
      trafficJson ? `upload=${trafficJson.uploadTotal} download=${trafficJson.downloadTotal}` : traffic.text
    );

    const rules = await callTool(mcp, 'get_rules', { limit: 10 });
    const rulesJson = rules.isError ? null : JSON.parse(rules.text);
    record(
      'get_rules',
      Boolean(rulesJson && Array.isArray(rulesJson.rules) && typeof rulesJson.total === 'number'),
      rulesJson ? `returned=${rulesJson.returned} total=${rulesJson.total}` : rules.text
    );

    const configs = await callTool(mcp, 'get_configs');
    const configsJson = configs.isError ? null : JSON.parse(configs.text);
    record(
      'get_configs',
      Boolean(configsJson && typeof configsJson.mode === 'string'),
      configsJson ? `mode=${configsJson.mode}` : configs.text
    );

    if (mitmAdminUrl) {
      const mStatus = await callTool(mcp, 'mitm_status');
      if (!mStatus.isError) {
        const msJson = JSON.parse(mStatus.text);
        record('mitm_status', typeof msJson.running === 'boolean', `running=${msJson.running} records=${msJson.records}`);
        const mList = await callTool(mcp, 'mitm_list_requests', { limit: 20 });
        const mlJson = mList.isError ? null : JSON.parse(mList.text);
        record(
          'mitm_list_requests',
          Boolean(mlJson && Array.isArray(mlJson.records)),
          mlJson ? `returned=${mlJson.records.length} total=${mlJson.total}` : mList.text
        );
        if (mlJson && Array.isArray(mlJson.records) && mlJson.records.length > 0) {
          const target = mlJson.records.find((r) => !r.tunneled && r.status === 200) ?? mlJson.records[0];
          const recId = target.id;
          const mDet = await callTool(mcp, 'mitm_get_request_detail', { id: recId });
          const mdJson = mDet.isError ? null : JSON.parse(mDet.text);
          const previewLen = mdJson && mdJson.respPreview && typeof mdJson.respPreview.text === 'string'
            ? mdJson.respPreview.text.length
            : 0;
          const expectBody = !target.tunneled && target.status === 200;
          record(
            'mitm_get_request_detail',
            Boolean(mdJson && mdJson.record && mdJson.record.id === recId && (!expectBody || previewLen > 0)),
            mdJson ? `id=${recId} host=${mdJson.record.host} status=${mdJson.record.status} respPreviewLen=${previewLen}` : mDet.text
          );
        }
      } else {
        warn('mitm_status', 'MITM proxy listener not active during step 90 (tested separately when MITM is enabled)');
      }
    }

    record('stdout protocol purity', mcp.protocolError() === '', mcp.protocolError());
  } finally {
    mcp.child.kill();
    await sleep(200);
  }

  const failed = results.filter((entry) => entry.status === 'FAIL');
  const warned = results.filter((entry) => entry.status === 'WARN');
  console.log(`\nRESULT ${failed.length === 0 ? 'PASS' : 'FAIL'}: ${results.length - failed.length - warned.length} pass, ${warned.length} warn, ${failed.length} fail`);
  if (evidenceDir) {
    mkdirSync(evidenceDir, { recursive: true });
    writeFileSync(
      join(evidenceDir, 'result-mcp-tools.json'),
      `${JSON.stringify({ controllerUrl, results, verdict: failed.length === 0 ? 'pass' : 'fail' }, null, 2)}\n`,
      'utf8'
    );
  }
  if (failed.length > 0) {
    console.error('failed checks:', failed.map((entry) => entry.name).join(', '));
    process.exitCode = 1;
  }
}

main().catch((error) => {
  console.error('verify-device failed:', error);
  process.exitCode = 1;
});
