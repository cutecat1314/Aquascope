// Legacy rule documents -> synthetic module migration.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const legacy = f.load('LegacyRules', path.join(ROOT, 'mihomo/app/ets/data'));

function io(files) {
  return { readText: (p) => (Object.prototype.hasOwnProperty.call(files, p) ? files[p] : null) };
}

test('surge rules map to kernel spelling, catch-all last, unsupported reported', () => {
  const out = legacy.translateSurgeRules({
    enabled: true,
    list: [
      { type: 'DOMAIN-SUFFIX', value: 'ads.test', policy: 'REJECT' },
      { type: 'DEST-PORT', value: '443', policy: 'DIRECT', noResolve: true },
      { type: 'FINAL', value: '', policy: 'PROXY' },
      { type: 'URL-REGEX', value: '^https://x', policy: 'REJECT' },
      { type: 'DOMAIN', value: 'off.test', policy: 'REJECT', enabled: false },
      { type: 'DOMAIN', value: '', policy: 'DIRECT' },
    ],
  });
  assert.deepEqual(out.lines, [
    'DOMAIN-SUFFIX,ads.test,REJECT',
    'DEST-PORT,443,DIRECT,no-resolve',
    'MATCH,PROXY',
  ]);
  assert.equal(out.skipped.length, 1);
  assert.equal(out.unsupported.length, 1);
  assert.match(out.unsupported[0], /URL-REGEX/);
});

test('a disabled surge document contributes nothing', () => {
  const out = legacy.translateSurgeRules({ enabled: false, list: [{ type: 'DOMAIN', value: 'a', policy: 'REJECT' }] });
  assert.deepEqual(out.lines, []);
});

test('hosts skip folders, disabled entries and server: routing', () => {
  const out = legacy.translateLegacyHosts({
    enabled: true,
    list: [
      { host: 'API.Test', toAddress: '127.0.0.1' },
      { host: '*.wild.test', toAddress: '1.2.3.4' },
      { host: 'off.test', toAddress: '1.1.1.1', enabled: false },
      { host: 'folder', toAddress: '1.1.1.1', isFolder: true },
      { host: 'server.test', toAddress: 'server:proxy' },
      { host: '', toAddress: '1.1.1.1' },
    ],
  });
  assert.deepEqual(out.lines, ['api.test = 127.0.0.1', '*.wild.test = 1.2.3.4']);
  assert.equal(out.skipped.length, 2);
});

test('plugin bodies fold their rule/host sections into the synthetic module', () => {
  const out = legacy.translateLegacyPlugins({
    enabled: true,
    list: [
      {
        name: 'adblock',
        module: '#!name=adblock\n[Rule]\nDOMAIN-SUFFIX,ads.test,REJECT\n[Host]\ncdn.test = 9.9.9.9\n',
      },
      { name: 'empty', module: '' },
      { name: 'off', module: '#!name=off\n[Rule]\nDOMAIN,off.test,REJECT\n', enabled: false },
    ],
  });
  assert.deepEqual(out.rules, ['DOMAIN-SUFFIX,ads.test,REJECT']);
  assert.deepEqual(out.hosts, ['cdn.test: 9.9.9.9']);
  assert.equal(out.dns.length, 0);
  assert.equal(out.skipped.length, 1);
});

test('built module text parses back into rule/dns/host sources with one stable id', () => {
  const text = legacy.buildLegacyModuleText(
    ['DOMAIN-SUFFIX,ads.test,REJECT', 'MATCH,DIRECT'],
    ['api.test = 127.0.0.1'],
    [],
  );
  const report = legacy.legacySourcesFromText(text);
  assert.equal(report.ok, true);
  assert.equal(report.rules, 2);
  assert.equal(report.hosts, 1);
  assert.equal(report.sources.rule[0].moduleId, 'legacy-console');
  assert.equal(report.sources.host[0].moduleId, 'legacy-console');
  assert.match(report.sources.rule[0].raw, /\[Host\]/);
});

test('collect reads documents, reports inert ones and tolerates malformed JSON', () => {
  const files = {
    '/f/request_surge.json': JSON.stringify({
      enabled: true,
      list: [{ type: 'DOMAIN', value: 'a.test', policy: 'REJECT' }],
    }),
    '/f/hosts.json': JSON.stringify({
      enabled: true,
      list: [{ host: 'a.test', toAddress: '127.0.0.1' }],
    }),
    '/f/.aquascope/request_rewrite.json': JSON.stringify({ enabled: true, list: [{}, {}] }),
    '/f/request_block.json': '{not json',
  };
  const report = legacy.collectLegacySources(io(files), '/f');
  assert.equal(report.ok, true);
  assert.equal(report.rules, 1);
  assert.equal(report.hosts, 1);
  assert.ok(report.skipped.some((line) => line.indexOf('rewrite：') === 0));
  assert.ok(report.skipped.some((line) => line.indexOf('不是合法 JSON') > 0));
});

test('collect with no legacy documents returns empty sources', () => {
  const report = legacy.collectLegacySources(io({}), '/f');
  assert.equal(report.ok, true);
  assert.equal(report.moduleText, '');
  assert.deepEqual(report.sources.rule, []);
  assert.equal(report.unsupported.length, 0);
});

test('block rules become anchored regexes; response blocking is reported', () => {
  const out = legacy.translateLegacyBlocks({
    enabled: true,
    list: [
      { url: 'https://ads.test/*', type: 'blockRequest' },
      { url: 'https://bad.test/a?b=1', type: 'blockRequest' },
      { url: 'https://resp.test/*', type: 'blockResponse' },
      { url: '', type: 'blockRequest' },
    ],
  });
  assert.deepEqual(out.patterns, [
    '^https://ads\\.test/.*$',
    '^https://bad\\.test/a\\?b=1$',
  ]);
  assert.equal(out.unsupported.length, 1);
  assert.equal(out.skipped.length, 1);
});

test('map sidecars inline the body and keep headers as JSON text', () => {
  const files = {
    '/f/request_map/v1.json': JSON.stringify({
      statusCode: 201,
      headers: { 'Content-Type': 'application/json', 'X-Map': 'local' },
      body: '{"ok":true}',
    }),
    '/f/request_map/body.txt': 'from-file',
    '/f/request_map/file.json': JSON.stringify({ status: 200, bodyFile: 'request_map/body.txt' }),
    '/f/request_map/script.json': JSON.stringify({ script: 'return 1', body: 'x' }),
    '/f/request_map/slow.json': JSON.stringify({ body: 'x' }),
  };
  const doc = {
    enabled: true,
    list: [
      { url: 'https://api.test/v1/*', itemPath: 'request_map/v1.json' },
      { url: 'https://api.test/file', itemPath: 'request_map/file.json' },
      { url: 'https://api.test/script', itemPath: 'request_map/script.json' },
      { url: 'https://api.test/missing', itemPath: 'request_map/nope.json' },
      { url: 'https://api.test/slow', itemPath: 'request_map/slow.json', enabled: false },
    ],
  };
  const out = legacy.translateLegacyMaps(doc, io(files), '/f');
  assert.equal(out.entries.length, 2);
  assert.deepEqual(out.entries[0], {
    pattern: '^https://api\\.test/v1/.*$',
    status: 201,
    headersJson: JSON.stringify({ 'Content-Type': 'application/json', 'X-Map': 'local' }),
    body: '{"ok":true}',
  });
  assert.equal(out.entries[1].body, 'from-file');
  assert.equal(out.entries[1].status, 200);
  assert.equal(out.skipped.length, 2);
});

test('rewrite sidecars map redirects to URL Rewrite lines', () => {
  const files = {
    '/f/.aquascope/request_rewrite.json': JSON.stringify({
      enabled: true,
      list: [
        { url: 'https://old.test/*', rewritePath: 'rewrite/a.json' },
        { url: 'https://head.test/*', rewritePath: 'rewrite/b.json' },
        { url: 'https://forward.test/x', rewritePath: 'rewrite/c.json' },
      ],
    }),
    '/f/.aquascope/rewrite/a.json': JSON.stringify({
      values: { type: 'redirect', redirectUrl: 'https://new.test/', statusCode: 301 },
    }),
    '/f/.aquascope/rewrite/b.json': JSON.stringify({
      values: { type: 'requestUpdate', headers: { 'X-Test': '1' } },
    }),
    '/f/.aquascope/rewrite/c.json': JSON.stringify({
      values: { type: 'requestUpdate', target_url: 'https://new.test/moved' },
    }),
  };
  const doc = JSON.parse(files['/f/.aquascope/request_rewrite.json']);
  const out = legacy.translateLegacyRewrites(doc, io(files), '/f');
  assert.deepEqual(out.lines, [
    '^https://old\\.test/.*$ https://new.test/ 301',
    '^https://forward\\.test/x$ https://new.test/moved',
  ]);
  assert.equal(out.unsupported.length, 1);
});

test('collect exposes migrated block/map/rewrite rules to the proxy', () => {
  const files = {
    '/f/request_block.json': JSON.stringify({
      enabled: true,
      list: [{ url: 'https://ads.test/*', type: 'blockRequest' }],
    }),
    '/f/request_map.json': JSON.stringify({
      enabled: true,
      list: [{ url: 'https://api.test/v1/*', itemPath: 'request_map/v1.json' }],
    }),
    '/f/request_map/v1.json': JSON.stringify({ statusCode: 200, body: 'local' }),
    '/f/.aquascope/request_rewrite.json': JSON.stringify({
      enabled: true,
      list: [{ url: 'https://old.test/*', rewritePath: 'rewrite/a.json' }],
    }),
    '/f/.aquascope/rewrite/a.json': JSON.stringify({
      values: { type: 'redirect', redirectUrl: 'https://new.test/', statusCode: 302 },
    }),
  };
  const report = legacy.collectLegacySources(io(files), '/f');
  assert.equal(report.ok, true);
  assert.equal(report.blocks, 1);
  assert.equal(report.maps, 1);
  assert.equal(report.rewrites, 1);
  assert.equal(report.mitm.blocks[0], '^https://ads\\.test/.*$');
  assert.equal(report.mitm.maps[0].body, 'local');
  assert.equal(report.mitm.rewrites[0], '^https://old\\.test/.*$ https://new.test/ 302');
});

test('rewrite header, body and query operations are reported one by one as unsupported', () => {
  const files = {
    '/f/.aquascope/request_rewrite.json': JSON.stringify({
      enabled: true,
      list: [
        { url: 'https://h.test/*', rewritePath: 'rewrite/header.json' },
        { url: 'https://b.test/*', rewritePath: 'rewrite/body.json' },
        { url: 'https://q.test/*', rewritePath: 'rewrite/query.json' },
      ],
    }),
    '/f/.aquascope/rewrite/header.json': JSON.stringify({
      values: { type: 'replaceRequestHeader', headers: { 'X-Test': '1' } },
    }),
    '/f/.aquascope/rewrite/body.json': JSON.stringify({
      values: { type: 'replaceRequestBody', body: 'replaced' },
    }),
    '/f/.aquascope/rewrite/query.json': JSON.stringify({
      values: { type: 'addQueryParam', key: 'a', value: '1' },
    }),
  };
  const doc = JSON.parse(files['/f/.aquascope/request_rewrite.json']);
  const out = legacy.translateLegacyRewrites(doc, io(files), '/f');
  assert.deepEqual(out.lines, []);
  assert.equal(out.unsupported.length, 3);
  assert.match(out.unsupported[0], /https:\/\/h\.test\/\*.*头部操作.*replaceRequestHeader/);
  assert.match(out.unsupported[1], /https:\/\/b\.test\/\*.*正文操作.*replaceRequestBody/);
  assert.match(out.unsupported[2], /https:\/\/q\.test\/\*.*查询参数操作.*addQueryParam/);
});

test('inline rewrite items are reported per enabled operation', () => {
  const files = {
    '/f/.aquascope/request_rewrite.json': JSON.stringify({
      enabled: true,
      list: [
        { url: 'https://inline.test/*', rewritePath: 'rewrite/inline.json' },
      ],
    }),
    '/f/.aquascope/rewrite/inline.json': JSON.stringify({
      enabled: true,
      items: [
        { type: 'removeQueryParam', key: 'debug' },
        { type: 'replaceResponseBody', body: 'x' },
        { type: 'replaceResponseHeader', headers: { A: 'b' }, enabled: false },
      ],
    }),
  };
  const doc = JSON.parse(files['/f/.aquascope/request_rewrite.json']);
  const out = legacy.translateLegacyRewrites(doc, io(files), '/f');
  assert.equal(out.unsupported.length, 2);
  assert.match(out.unsupported[0], /查询参数操作（removeQueryParam）/);
  assert.match(out.unsupported[1], /正文操作（replaceResponseBody）/);
});

test('block response blocking is named in the unsupported report', () => {
  const out = legacy.translateLegacyBlocks({
    enabled: true,
    list: [{ url: 'https://resp.test/*', type: 'blockResponse' }],
  });
  assert.equal(out.patterns.length, 0);
  assert.equal(out.unsupported.length, 1);
  assert.match(out.unsupported[0], /响应屏蔽/);
});

test('breakpoint and crypto documents are reported unsupported with their enabled counts', () => {
  const files = {
    '/f/request_breakpoint.json': JSON.stringify({
      enabled: true,
      list: [
        { url: 'https://a.test/*' },
        { url: 'https://b.test/*', enabled: false },
        { url: 'https://c.test/*' },
      ],
    }),
    '/f/request_crypto.json': JSON.stringify({
      enabled: true,
      list: [
        { name: 'dec', urlPattern: '^https://a.test/' },
        { name: 'enc', urlPattern: '^https://b.test/' },
      ],
    }),
  };
  const report = legacy.collectLegacySources(io(files), '/f');
  assert.equal(report.ok, true);
  assert.equal(report.unsupported.length, 2);
  assert.match(report.unsupported[0], /request_breakpoint\.json：2 条未迁移/);
  assert.match(report.unsupported[1], /request_crypto\.json：2 条未迁移/);
});

test('disabled or empty breakpoint and crypto documents are not reported', () => {
  const files = {
    '/f/request_breakpoint.json': JSON.stringify({ enabled: true, list: [] }),
    '/f/request_crypto.json': JSON.stringify({ enabled: false, list: [{ name: 'x', urlPattern: '.*' }] }),
  };
  const report = legacy.collectLegacySources(io(files), '/f');
  assert.equal(report.unsupported.length, 0);
});
