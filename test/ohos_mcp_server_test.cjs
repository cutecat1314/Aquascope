const assert = require('node:assert/strict');
const http = require('node:http');
const path = require('node:path');
const test = require('node:test');
const { pathToFileURL } = require('node:url');

const ROOT = path.resolve(__dirname, '..');
const SRC = path.join(ROOT, 'mcp', 'src');

async function load(name) {
  return import(pathToFileURL(path.join(SRC, `${name}.ts`)).href);
}

async function startServer(handler) {
  const server = http.createServer(handler);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  return {
    url: `http://127.0.0.1:${address.port}`,
    close: () => new Promise((resolve) => server.close(resolve))
  };
}

function readJson(req) {
  return new Promise((resolve) => {
    let body = '';
    req.on('data', (chunk) => {
      body += chunk;
    });
    req.on('end', () => resolve(body.length > 0 ? JSON.parse(body) : null));
  });
}

test('normalizeBaseUrl accepts loopback only', async () => {
  const { normalizeBaseUrl } = await load('controller');
  assert.equal(normalizeBaseUrl('http://127.0.0.1:9090/'), 'http://127.0.0.1:9090');
  assert.equal(normalizeBaseUrl('http://localhost:9090'), 'http://localhost:9090');
  assert.throws(() => normalizeBaseUrl('http://192.168.1.2:9090'), /loopback/);
  assert.throws(() => normalizeBaseUrl('https://127.0.0.1:9090'), /http/);
  assert.throws(() => normalizeBaseUrl('http://127.0.0.1:9090/api'), /path/);
  assert.throws(() => normalizeBaseUrl('not a url'), /valid URL/);
});

test('ControllerClient requires a non-empty secret', async () => {
  const { ControllerClient } = await load('controller');
  assert.throws(() => new ControllerClient({ baseUrl: 'http://127.0.0.1:9090', secret: '  ' }), /secret is empty/);
});

test('ControllerClient sends the bearer secret and parses version', async () => {
  const { ControllerClient } = await load('controller');
  let seenAuth = '';
  const server = await startServer((req, res) => {
    seenAuth = req.headers.authorization ?? '';
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ version: 'v1.19.35' }));
  });
  try {
    const client = new ControllerClient({ baseUrl: server.url, secret: 's3cret' });
    assert.deepEqual(await client.getVersion(), { version: 'v1.19.35' });
    assert.equal(seenAuth, 'Bearer s3cret');
  } finally {
    await server.close();
  }
});

test('ControllerClient maps auth and not-found errors to hints', async () => {
  const { ControllerClient } = await load('controller');
  const server = await startServer((req, res) => {
    if (req.url === '/version') {
      res.writeHead(401, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ message: 'Unauthorized' }));
      return;
    }
    res.writeHead(404, { 'Content-Type': 'text/plain' });
    res.end('not found');
  });
  try {
    const client = new ControllerClient({ baseUrl: server.url, secret: 'x' });
    await assert.rejects(client.getVersion(), (err) => {
      assert.equal(err.status, 401);
      assert.match(err.hint, /secret/);
      assert.doesNotMatch(err.message, /x/);
      return true;
    });
    await assert.rejects(client.getProxies(), (err) => {
      assert.equal(err.status, 404);
      assert.match(err.hint, /list_proxies/);
      return true;
    });
  } finally {
    await server.close();
  }
});

test('selectProxy sends PUT with the member name', async () => {
  const { ControllerClient } = await load('controller');
  let method = '';
  let body = null;
  const server = await startServer(async (req, res) => {
    method = req.method ?? '';
    body = await readJson(req);
    res.writeHead(204);
    res.end();
  });
  try {
    const client = new ControllerClient({ baseUrl: server.url, secret: 's' });
    await client.selectProxy('Proxy', 'HK 01');
    assert.equal(method, 'PUT');
    assert.deepEqual(body, { name: 'HK 01' });
  } finally {
    await server.close();
  }
});

test('delay tests and provider update hit the expected endpoints', async () => {
  const { ControllerClient } = await load('controller');
  const seen = [];
  const server = await startServer((req, res) => {
    seen.push(`${req.method} ${req.url}`);
    res.writeHead(200, { 'Content-Type': 'application/json' });
    if (req.url.includes('/group/')) res.end(JSON.stringify({ a: 12, b: 0 }));
    else if (req.url.includes('/delay')) res.end(JSON.stringify({ delay: 42 }));
    else res.end('{}');
  });
  try {
    const client = new ControllerClient({ baseUrl: server.url, secret: 's' });
    assert.deepEqual(await client.testDelay('HK', 'https://example.com', 3000), { delay: 42 });
    assert.deepEqual(await client.testGroupDelay('Proxy', 'https://example.com', 3000), { a: 12, b: 0 });
    await client.updateSubscription('sub one');
    assert.match(seen[0], /^GET \/proxies\/HK\/delay\?url=.*timeout=3000$/);
    assert.match(seen[1], /^GET \/group\/Proxy\/delay/);
    assert.match(seen[2], /^PUT \/providers\/proxies\/sub%20one$/);
  } finally {
    await server.close();
  }
});

test('redaction masks credentials in text and URLs', async () => {
  const { redactText, redactUrl, redactDeep } = await load('redact');
  assert.equal(redactText('Authorization: Bearer abcdefgh12345678'), 'Authorization: Bearer [redacted]');
  assert.equal(redactText('token=abcd1234&user=bob'), 'token=[redacted]&user=bob');
  assert.equal(redactText('https://user:pass@example.com/x'), 'https://[redacted]@example.com/x');
  assert.equal(
    redactUrl('https://sub.example.com/link?token=abc&name=hk'),
    'https://sub.example.com/link?token=%5Bredacted%5D&name=hk'
  );
  const deep = redactDeep({ secret: 'x', nested: { cookie: 'c' }, list: [{ password: 'p' }], keep: 1 });
  assert.deepEqual(deep, { secret: '[redacted]', nested: { cookie: '[redacted]' }, list: [{ password: '[redacted]' }], keep: 1 });
});

test('list_proxies separates groups from nodes', async () => {
  const { TOOL_DEFINITIONS } = await load('tools');
  const tool = TOOL_DEFINITIONS.find((entry) => entry.name === 'list_proxies');
  const client = {
    getProxies: async () => ({
      proxies: {
        Proxy: { type: 'Selector', now: 'HK', all: ['HK', 'US'] },
        HK: { type: 'Vmess', alive: true, history: [{ delay: 80 }] },
        US: { type: 'Vmess', alive: false, history: [] }
      }
    })
  };
  const result = await tool.handler(client, {});
  assert.equal(result.groups.length, 1);
  assert.equal(result.groups[0].now, 'HK');
  assert.deepEqual(result.groups[0].members, [
    { name: 'HK', type: 'Vmess', alive: true, lastDelay: 80 },
    { name: 'US', type: 'Vmess', alive: false, lastDelay: 0 }
  ]);
  assert.equal(result.nodes.length, 0);
});

test('get_recent_connections sorts, filters and limits', async () => {
  const { TOOL_DEFINITIONS } = await load('tools');
  const tool = TOOL_DEFINITIONS.find((entry) => entry.name === 'get_recent_connections');
  const client = {
    getConnections: async () => ({
      connections: [
        { id: 'a', start: '2026-12-17T01:00:00Z', metadata: { host: 'a.com', network: 'tcp' }, upload: 1, download: 2 },
        { id: 'b', start: '2026-12-17T01:00:05Z', metadata: { host: 'b.com', network: 'udp' }, upload: 3, download: 4 },
        { id: 'c', start: '2026-12-17T00:59:00Z', metadata: { host: 'c.com' } }
      ]
    })
  };
  const result = await tool.handler(client, { limit: 2 });
  assert.equal(result.total, 3);
  assert.deepEqual(result.connections.map((entry) => entry.id), ['b', 'a']);
  const filtered = await tool.handler(client, { since: Date.parse('2026-12-17T01:00:00Z') });
  assert.deepEqual(filtered.connections.map((entry) => entry.id), ['b', 'a']);
});

test('select_proxy validates membership and confirms the switch', async () => {
  const { TOOL_DEFINITIONS } = await load('tools');
  const tool = TOOL_DEFINITIONS.find((entry) => entry.name === 'select_proxy');
  let now = 'HK';
  const calls = [];
  const client = {
    getProxies: async () => ({ proxies: { Proxy: { type: 'Selector', now, all: ['HK', 'US'] } } }),
    selectProxy: async (group, name) => {
      calls.push([group, name]);
      now = name;
    }
  };
  assert.deepEqual(await tool.handler(client, { group: 'Proxy', name: 'US' }), { group: 'Proxy', name: 'US', applied: true });
  assert.deepEqual(calls, [['Proxy', 'US']]);
  await assert.rejects(tool.handler(client, { group: 'Proxy', name: 'JP' }), /valid members: HK, US/);
  await assert.rejects(tool.handler(client, { group: 'Nope', name: 'US' }), /does not exist/);
  client.selectProxy = async () => {};
  await assert.rejects(tool.handler(client, { group: 'Proxy', name: 'HK' }), /still points at "US"/);
});

test('test_delay rejects non-http urls and reports health', async () => {
  const { TOOL_DEFINITIONS } = await load('tools');
  const tool = TOOL_DEFINITIONS.find((entry) => entry.name === 'test_delay');
  const client = { testDelay: async () => ({ delay: 42 }) };
  assert.deepEqual(await tool.handler(client, { name: 'HK' }), { name: 'HK', delay: 42, healthy: true });
  await assert.rejects(tool.handler(client, { name: 'HK', url: 'ftp://x' }), /http\(s\) URL/);
  await assert.rejects(tool.handler(client, { name: 'HK', timeoutMs: 10 }), /between 1000 and 30000/);
});

test('test_group_delay sorts results by delay', async () => {
  const { TOOL_DEFINITIONS } = await load('tools');
  const tool = TOOL_DEFINITIONS.find((entry) => entry.name === 'test_group_delay');
  const client = { testGroupDelay: async () => ({ slow: 300, fast: 20, dead: 0 }) };
  const result = await tool.handler(client, { group: 'Proxy' });
  assert.deepEqual(result.results.map((entry) => entry.name), ['dead', 'fast', 'slow']);
  assert.equal(result.results[1].healthy, true);
});

test('serializeForMcp redacts secrets and subscription urls', async () => {
  const { serializeForMcp } = await load('tools');
  const text = serializeForMcp({
    provider: 'sub',
    url: 'https://sub.example.com/api?token=abc&type=clash',
    secret: 'topsecret',
    connections: [{ metadata: { cookie: 'c=1' } }]
  });
  assert.doesNotMatch(text, /topsecret/);
  assert.doesNotMatch(text, /token=abc/);
  assert.match(text, /\[redacted\]/);
});

test('originAllowed only accepts configured origins', async () => {
  const { originAllowed } = await load('tools');
  assert.equal(originAllowed('http://127.0.0.1:5173', ['http://127.0.0.1:5173']), true);
  assert.equal(originAllowed(undefined, ['http://127.0.0.1:5173']), false);
  assert.equal(originAllowed('https://evil.example', ['http://127.0.0.1:5173']), false);
});

test('http origin policy: missing header allowed, unknown/malformed origins 403', async () => {
  const { parseAllowedOrigins, decideOrigin, normalizeOrigin } = await load('origin');
  assert.equal(normalizeOrigin('https://desktop.example'), 'https://desktop.example');
  assert.equal(normalizeOrigin('https://desktop.example/path'), null);
  assert.equal(normalizeOrigin('file:///etc/passwd'), null);
  assert.equal(normalizeOrigin('https://desktop.example?x=1'), null);
  assert.deepEqual(parseAllowedOrigins(' https://a.example , https://b.example:8443, bad, '), [
    'https://a.example',
    'https://b.example:8443'
  ]);
  assert.deepEqual(decideOrigin(undefined, []), { allowed: true, status: 200 });
  assert.equal(decideOrigin('https://evil.example', ['https://a.example']).status, 403);
  assert.equal(decideOrigin('not-a-url', ['https://a.example']).status, 403);
  assert.deepEqual(decideOrigin('https://a.example', ['https://a.example']), { allowed: true, status: 200 });
});

test('new diagnostic and MITM MCP tools are registered and call loopback endpoints', async () => {
  const { ControllerClient } = await load('controller');
  const { TOOL_DEFINITIONS, findTool } = await load('tools');

  for (const name of ['get_rules', 'close_connection', 'get_configs', 'mitm_status', 'mitm_list_requests', 'mitm_get_request_detail']) {
    assert.ok(findTool(name), `missing MCP tool: ${name}`);
  }
  assert.equal(TOOL_DEFINITIONS.length, 14);

  const kernel = await startServer((req, res) => {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    if (req.url === '/rules') {
      res.end(JSON.stringify({ rules: [{ type: 'DOMAIN-SUFFIX', payload: 'example.com', proxy: 'MITM' }, { type: 'MATCH', payload: '', proxy: 'DIRECT' }] }));
      return;
    }
    if (req.method === 'DELETE' && req.url === '/connections/conn-1') {
      res.end('');
      return;
    }
    if (req.url === '/configs') {
      res.end(JSON.stringify({ mode: 'rule', port: 7890 }));
      return;
    }
    res.end('{}');
  });
  const mitmAdmin = await startServer((req, res) => {
    assert.equal(req.headers.authorization, 'Bearer s3cret');
    res.writeHead(200, { 'Content-Type': 'application/json' });
    if (req.url === '/mitm/status') {
      res.end(JSON.stringify({ running: true, records: 1 }));
      return;
    }
    if (req.url.startsWith('/mitm/records?')) {
      res.end(JSON.stringify({ total: 1, records: [{ id: 'rec-1', host: 'example.com', method: 'GET', status: 200 }] }));
      return;
    }
    if (req.url === '/mitm/records/rec-1') {
      res.end(JSON.stringify({ record: { id: 'rec-1', host: 'example.com' }, respPreview: { ok: true, kind: 'json', text: '{"ok":true}' } }));
      return;
    }
    res.writeHead(404);
    res.end('{}');
  });

  try {
    const client = new ControllerClient({ baseUrl: kernel.url, mitmAdminUrl: mitmAdmin.url, secret: 's3cret' });
    const rulesRes = await findTool('get_rules').handler(client, { query: 'example' });
    assert.equal(rulesRes.returned, 1);
    const closed = await findTool('close_connection').handler(client, { id: 'conn-1' });
    assert.equal(closed.closed, true);
    const cfg = await findTool('get_configs').handler(client, {});
    assert.equal(cfg.mode, 'rule');
    const st = await findTool('mitm_status').handler(client, {});
    assert.equal(st.running, true);
    const list = await findTool('mitm_list_requests').handler(client, { host: 'example.com', limit: 10 });
    assert.equal(list.records.length, 1);
    const detail = await findTool('mitm_get_request_detail').handler(client, { id: 'rec-1' });
    assert.equal(detail.respPreview.kind, 'json');
  } finally {
    await kernel.close();
    await mitmAdmin.close();
  }
});
