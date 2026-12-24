// Unit tests for Aquascope's multi-profile store, core log console model, and diagnostics toolbox model.
const test = require('node:test');
const assert = require('node:assert/strict');
const { fixture } = require('./support/ohos_runtime.cjs');

const fx = fixture();
const profiles = fx.load('../mihomo/data/ProfileStore');
const logs = fx.load('../mihomo/data/CoreLogModel');
const toolbox = fx.load('../mihomo/data/CoreToolboxModel');
const resources = fx.load('../mihomo/data/CoreResourcesModel');
const trafficStats = fx.load('../mihomo/data/CoreTrafficStatsModel');
const proxyPrefs = fx.load('../mihomo/data/ProxyPrefsModel');
const nodeImport = fx.load('../mihomo/data/NodeImportModel');
const customRules = fx.load('../mihomo/data/CustomRuleModel');
const yamlSections = fx.load('../mihomo/config/YamlProxySections');
const mediaUnlock = fx.load('../mihomo/data/MediaUnlockModel');
const proxyBackup = fx.load('../mihomo/data/ProxyBackupModel');
const profileMerge = fx.load('../mihomo/data/ProfileMergeModel');
const connectionsModel = fx.load('../mihomo/data/ConnectionsModel');
const subscription = fx.load('../mihomo/data/Subscription');
const deeplink = fx.load('../mihomo/data/MihomoDeepLink');

function memProfileIo() {
  const map = new Map();
  return {
    map,
    exists: (p) => map.has(p),
    readText: (p) => {
      if (!map.has(p)) throw new Error(`ENOENT ${p}`);
      return map.get(p);
    },
    writeText: (p, text) => { map.set(p, text); },
    remove: (p) => { map.delete(p); },
  };
}

test('ProfileStore saves, lists, switches, and deletes profiles with ImportGuard validation', () => {
  const io = memProfileIo();
  const dir = '/app/files';

  // Rejects non-http(s) URL, traversal name, and HTML content
  assert.equal(profiles.saveProfile(io, dir, {
    name: 'bad-scheme', url: 'file:///etc/passwd', content: 'mixed-port: 7890\n'
  }).ok, false);
  assert.equal(profiles.saveProfile(io, dir, {
    name: '../evil', content: 'mixed-port: 7890\n'
  }).ok, false);
  assert.equal(profiles.saveProfile(io, dir, {
    name: 'html-page', content: '<html><body>404</body></html>'
  }).ok, false);

  // Saves URL profile with redacted sourceHost
  const first = profiles.saveProfile(io, dir, {
    name: '',
    url: 'https://user:secret@sub.example.com/clash?token=xyz',
    content: 'mixed-port: 7890\nrules:\n  - MATCH,DIRECT\n',
    now: 1000,
  });
  assert.equal(first.ok, true);
  assert.equal(first.record.name, 'sub.example.com');
  assert.equal(first.record.sourceHost, 'https://sub.example.com');

  // Saves pasted local profile
  const second = profiles.saveProfile(io, dir, {
    name: 'work-vpn',
    content: 'mixed-port: 7890\nmode: rule\nrules:\n  - MATCH,PROXY\n',
    now: 2000,
  });
  assert.equal(second.ok, true);
  assert.equal(second.record.sourceHost, 'local');

  let idx = profiles.loadProfileIndex(io, dir);
  assert.equal(idx.items.length, 2);
  assert.equal(idx.activeId, first.record.id);

  // Switch active profile & read content
  assert.equal(profiles.markActiveProfile(io, dir, second.record.id), true);
  assert.match(profiles.readProfileContent(io, dir, second.record.id), /MATCH,PROXY/);
  idx = profiles.loadProfileIndex(io, dir);
  assert.equal(idx.activeId, second.record.id);

  // Delete active profile falls back to remaining profile
  assert.equal(profiles.deleteProfile(io, dir, second.record.id), true);
  idx = profiles.loadProfileIndex(io, dir);
  assert.equal(idx.items.length, 1);
  assert.equal(idx.activeId, first.record.id);
});

test('CoreLogModel parses buffered/live logs, redacts URLs, and filters by level & keyword', () => {
  const buffered = logs.parseCoreLogsJson(JSON.stringify([
    { LogLevel: 1, Payload: '[TUN] ready', time: 1700000000000 },
    { LogLevel: 2, Payload: 'fetch https://u:p@sub.example.com/path?token=abc failed', time: 1700000001000 },
    { LogLevel: 3, Payload: 'dial error: timeout', time: 1700000002000 },
  ]));
  assert.equal(buffered.length, 3);
  assert.equal(buffered[0].level, 'info');
  assert.equal(buffered[1].level, 'warning');
  assert.ok(!buffered[1].payload.includes('token=abc'));
  assert.ok(!buffered[1].payload.includes('u:p'));
  assert.ok(buffered[1].payload.includes('https://sub.example.com/<redacted>'));

  const live = logs.parseLiveLogMessage(JSON.stringify({
    type: 'log',
    data: { type: 'info', payload: '[DNS] updated system dns', time: 1700000003000 },
  }));
  assert.ok(live !== null);
  assert.equal(live.level, 'info');
  assert.equal(logs.parseLiveLogMessage('{"type":"TUN_CREATED"}'), null);

  const combined = logs.appendCoreLog(buffered, live, 3);
  assert.equal(combined.length, 3);
  assert.equal(combined[2].payload, '[DNS] updated system dns');

  assert.equal(logs.filterCoreLogs(buffered, 'error', '').length, 1);
  assert.equal(logs.filterCoreLogs(buffered, 'all', 'tun').length, 1);
  assert.match(logs.formatLogClock(1700000000000), /^\d{2}:\d{2}:\d{2}$/);
});

test('CoreToolboxModel builds DNS/route-trace requests and parses Go core results', () => {
  assert.deepEqual(JSON.parse(toolbox.buildDnsQueryRequest(' example.com ', 'aaaa', 'system')), {
    domain: 'example.com', type: 'AAAA', mode: 'system', server: '',
  });
  const dns = toolbox.parseDnsQueryResult(JSON.stringify({
    domain: 'example.com',
    type: 'A',
    rcode: 'NOERROR',
    route: 'fake-ip',
    outbound: 'DIRECT',
    elapsed: 12.34,
    answers: [{ type: 'A', data: '198.18.0.12', ttl: 1 }],
    hosts: [],
    error: '',
  }));
  assert.equal(dns.ok, true);
  assert.equal(dns.rcode, 'NOERROR');
  assert.equal(dns.route, 'fake-ip');
  assert.equal(dns.elapsedMs, 12.3);
  assert.equal(dns.answers.length, 1);
  assert.equal(dns.answers[0].data, '198.18.0.12');

  assert.deepEqual(JSON.parse(toolbox.buildRouteTraceRequest(' api.github.com ', 'udp', 53)), {
    target: 'api.github.com', network: 'udp', port: 53,
  });
  const trace = toolbox.parseRouteTraceResult(JSON.stringify({
    host: 'api.github.com',
    mode: 'rule',
    checked: 4,
    total: 120,
    'match-time': 1.85,
    'resolved-ips': ['140.82.113.5'],
    matched: { index: 3, type: 'DOMAIN-SUFFIX', payload: 'github.com', adapter: 'PROXY' },
    chains: [{ name: 'PROXY', type: 'Selector' }, { name: 'HK-01', type: 'Shadowsocks' }],
    error: '',
  }));
  assert.equal(trace.ok, true);
  assert.equal(trace.matchedRule, '#3 DOMAIN-SUFFIX(github.com)');
  assert.equal(trace.chainText, 'PROXY → HK-01');
  assert.deepEqual(trace.resolvedIps, ['140.82.113.5']);

  assert.equal(toolbox.formatCoreMemoryBytes('15728640'), '15.0 MiB');
  assert.equal(toolbox.formatCoreMemoryBytes('2048'), '2.0 KiB');
  assert.equal(toolbox.formatCoreMemoryBytes('0'), '-');
});

test('CoreToolboxModel parses dnsTrace and mrsLookup results', () => {
  assert.deepEqual(JSON.parse(toolbox.buildDnsTraceRequest(' www.example.com ')), { domain: 'www.example.com' });
  const dt = toolbox.parseDnsTraceResult(JSON.stringify({
    domain: 'www.example.com',
    'enhanced-mode': 'fake-ip',
    route: 'fake-ip',
    stage: 'lookup',
    'policy-match': 'PROXY',
    'fake-ip': '198.18.0.21',
    ips: ['93.184.216.34'],
    rule: 'MATCH',
    chains: [{ name: 'PROXY', type: 'Selector' }, { name: 'JP-01', type: 'Trojan' }],
    elapsed: 4.56,
    error: '',
  }));
  assert.equal(dt.ok, true);
  assert.equal(dt.fakeIp, '198.18.0.21');
  assert.equal(dt.chainText, 'PROXY → JP-01');
  assert.equal(dt.elapsedMs, 4.6);

  assert.deepEqual(JSON.parse(toolbox.buildMrsLookupRequest(' github.com ', false)), {
    target: 'github.com', resolve: false,
  });
  const mrs = toolbox.parseMrsLookupResult(JSON.stringify({
    target: 'github.com',
    ips: ['140.82.113.4'],
    matches: [{ kind: 'domain', name: 'github', via: 'domain', referenced: true }],
    elapsed: 2.1,
    error: '',
  }));
  assert.equal(mrs.ok, true);
  assert.equal(mrs.matches.length, 1);
  assert.equal(mrs.matches[0].name, 'github');
  assert.equal(mrs.matches[0].referenced, true);
});

test('CoreResourcesModel parses external providers and builds GeoDB requests', () => {
  const rows = resources.parseExternalProvidersJson(JSON.stringify([
    {
      name: 'z-rules',
      type: 'Rule',
      'vehicle-type': 'HTTP',
      count: 420,
      'update-at': '2026-12-24T08:15:00Z',
    },
    {
      name: 'a-nodes',
      type: 'Proxy',
      'vehicle-type': 'HTTP',
      count: 18,
      'update-at': '2026-12-24T08:00:00Z',
      'subscription-info': { Upload: 1024, Download: 2048, Total: 1048576, Expire: 1893456000 },
    },
  ]));
  assert.equal(rows.length, 2);
  assert.equal(rows[0].name, 'a-nodes');
  assert.equal(rows[0].count, 18);
  assert.ok(rows[0].subscriptionSummary.includes('已用'));
  assert.ok(rows[0].subscriptionSummary.includes('到期'));
  assert.equal(rows[1].name, 'z-rules');

  assert.deepEqual(JSON.parse(resources.buildUpdateGeoDataRequest('MMDB', 'geoip.metadb')), {
    'geo-type': 'MMDB', 'geo-name': 'geoip.metadb',
  });
  assert.equal(resources.GEO_DB_SPECS.length, 3);
});

test('ProxyPrefsModel sanitizes runtime prefs and validates testUrl', () => {
  const def = proxyPrefs.defaultProxyPrefs();
  assert.equal(def.quickResponse, true);
  assert.equal(def.closeOnSwitch, true);
  assert.equal(def.onlyStatisticsProxy, false);
  assert.equal(def.delayHistory, true);
  assert.equal(def.testUrl, proxyPrefs.DEFAULT_TEST_URL);

  const sanitized = proxyPrefs.sanitizeProxyPrefs({
    quickResponse: false,
    closeOnSwitch: false,
    onlyStatisticsProxy: true,
    delayHistory: false,
    testUrl: 'javascript:alert(1)',
  });
  assert.equal(sanitized.quickResponse, false);
  assert.equal(sanitized.onlyStatisticsProxy, true);
  assert.equal(sanitized.testUrl, proxyPrefs.DEFAULT_TEST_URL);

  const valid = proxyPrefs.sanitizeProxyPrefs({
    testUrl: 'https://cp.cloudflare.com/generate_204',
    autoUpdateSubscription: true,
    autoUpdateHours: 12,
  });
  assert.equal(valid.testUrl, 'https://cp.cloudflare.com/generate_204');
  assert.equal(valid.autoUpdateSubscription, true);
  assert.equal(valid.autoUpdateHours, 12);
  assert.equal(proxyPrefs.normalizeAutoUpdateHours(999), 24);
  assert.equal(proxyPrefs.isProfileDueForUpdate(1000, 1000 + 13 * 3600 * 1000, 12), true);
  assert.equal(proxyPrefs.isProfileDueForUpdate(1000, 1000 + 2 * 3600 * 1000, 12), false);
});

test('NodeImportModel parses share-link nodes and WARP responses into valid Clash YAML', () => {
  const parsed = nodeImport.parseNodesResponse(JSON.stringify({
    proxies: [
      { name: 'HK-01', type: 'ss', server: '1.2.3.4', port: 8388 },
      { name: 'HK-01', type: 'trojan', server: '5.6.7.8', port: 443 },
    ],
    invalid: 1,
    error: '',
  }));
  assert.equal(parsed.ok, true);
  assert.equal(parsed.proxies.length, 2);
  assert.equal(parsed.invalid, 1);

  const yaml = nodeImport.buildProfileYamlFromProxies(parsed.proxies, 'https://cp.cloudflare.com/generate_204');
  assert.match(yaml, /"name":"HK-01"/);
  assert.match(yaml, /"name":"HK-01-2"/);
  assert.match(yaml, /name: "AUTO"/);
  assert.match(yaml, /MATCH,PROXY/);

  const warp = nodeImport.parseWarpResponse(JSON.stringify({
    proxy: { name: 'Cloudflare WARP', type: 'wireguard', server: '162.159.192.1', port: 2408 },
    id: 'secret-id',
    token: 'secret-token',
  }));
  assert.equal(warp.ok, true);
  assert.equal(warp.serverSummary, '162.159.192.1:2408');
  assert.ok(!warp.serverSummary.includes('secret'));
});

test('CoreToolboxModel parses CoreStatus, STUN, LocalPing, Traceroute, and DelayRanking', () => {
  const status = toolbox.parseCoreStatusJson(JSON.stringify({
    physical: 20000000,
    'in-use': 12000000,
    reclaimable: 8000000,
    goroutines: 48,
    'heap-objects': 12345,
    rules: 300,
    proxies: 25,
    'proxy-groups': 4,
    'rule-providers': 2,
    'proxy-providers': 1,
    'geodata-use': 'MMDB, Site',
  }));
  assert.equal(status.ok, true);
  assert.equal(status.goroutines, 48);
  assert.equal(status.geodataUse, 'MMDB, Site');

  assert.deepEqual(JSON.parse(toolbox.buildStunTestRequest(' stun.cloudflare.com:3478 ', 'DIRECT')), {
    server: 'stun.cloudflare.com:3478', proxy: 'DIRECT',
  });
  const stun = toolbox.parseStunTestResult(JSON.stringify({
    server: 'stun.cloudflare.com:3478',
    'nat-type': 'full-cone',
    mapping: 'independent',
    filtering: 'independent',
    'external-ip': '203.0.113.10',
    'external-port': 54321,
    outbound: { chains: ['PROXY', 'HK-01'] },
    latency: 23.45,
    jitter: 1.23,
    'packet-loss': 0.02,
    error: '',
  }));
  assert.equal(stun.ok, true);
  assert.equal(stun.natType, 'full-cone');
  assert.equal(stun.externalAddress, '203.0.113.10:54321');
  assert.equal(stun.outboundChain, 'PROXY → HK-01');
  assert.equal(stun.packetLossPct, 2);

  assert.deepEqual(JSON.parse(toolbox.buildLocalPingRequest(' 1.1.1.1 ', 'tcp', 443, 4)), {
    target: '1.1.1.1', protocol: 'tcp', port: 443, count: 4, interval: 300, size: 32,
  });
  const ping = toolbox.parseLocalPingResult(JSON.stringify({
    target: '1.1.1.1',
    address: '1.1.1.1',
    protocol: 'tcp',
    port: 443,
    sent: 4,
    replies: [
      { seq: 1, status: 'ok', rtt: 10.0 },
      { seq: 2, status: 'ok', rtt: 20.0 },
      { seq: 3, status: 'timeout', rtt: 0 },
      { seq: 4, status: 'ok', rtt: 30.0 },
    ],
    error: '',
  }));
  assert.equal(ping.ok, true);
  assert.equal(ping.received, 3);
  assert.equal(ping.lossPct, 25);
  assert.equal(ping.avgMs, 20);

  const trace = toolbox.parseTracerouteResult(JSON.stringify({
    target: '1.1.1.1',
    address: '1.1.1.1',
    reached: 2,
    hops: [
      { ttl: 1, addrs: ['192.168.1.1'], sent: 2, received: 2, avg: 1.5 },
      { ttl: 2, addrs: ['1.1.1.1'], sent: 2, received: 2, avg: 12.4 },
    ],
    error: '',
  }));
  assert.equal(trace.ok, true);
  assert.equal(trace.reached, 2);
  assert.equal(trace.hops.length, 2);
  assert.equal(trace.hops[1].addrs, '1.1.1.1');

  assert.deepEqual(JSON.parse(toolbox.buildDelayRankingRequest(['HK-01'], 'https://cp.cloudflare.com/generate_204')), {
    members: [{ name: 'HK-01', proxy: 'HK-01', url: 'https://cp.cloudflare.com/generate_204' }],
  });
  const ranked = toolbox.parseDelayRankingJson(JSON.stringify([
    { name: 'HK-01', proxy: 'HK-01', stats: { score: 92, median: 45, availability: 0.98, samples: 12 } },
  ]));
  assert.equal(ranked.length, 1);
  assert.equal(ranked[0].score, 92);
  assert.equal(ranked[0].successRatePct, 98);
});

test('CoreToolboxModel builds SpeedTest requests, parses live/final SpeedTest, and sanitizes export file names', () => {
  assert.deepEqual(JSON.parse(toolbox.buildSpeedTestRequest('cloudflare', 'h3', 10, 8, '')), {
    provider: 'cloudflare',
    lang: 'zh',
    proxy: '',
    duration: 10,
    protocol: 'h3',
    streams: 8,
    'use-system-dns': false,
  });

  const live = toolbox.parseLiveSpeedTestMessage(JSON.stringify({
    type: 'speedTest',
    data: {
      provider: 'cloudflare',
      protocol: 'h3',
      phase: 'download',
      progress: 0.65,
      speed: 250_000_000,
      download: 0,
      upload: 0,
      latency: 32.4,
      jitter: 2.1,
      'exit-ip': '203.0.113.9',
      server: { city: 'Tokyo', country: 'JP', colo: 'NRT' },
      outbound: { chains: ['PROXY', 'JP-01'] },
      error: '',
    },
  }));
  assert.ok(live !== null);
  assert.equal(live.phase, 'download');
  assert.equal(live.progress, 0.65);
  assert.equal(live.serverLabel, 'Tokyo · JP · NRT');
  assert.equal(live.outboundChain, 'PROXY → JP-01');
  assert.equal(toolbox.parseLiveSpeedTestMessage('{"type":"log"}'), null);

  assert.equal(toolbox.formatBitsPerSecond(1_500_000_000), '1.50 Gbps');
  assert.equal(toolbox.formatBitsPerSecond(250_000_000), '250.0 Mbps');
  assert.equal(toolbox.formatBitsPerSecond(512_000), '512 Kbps');
  assert.equal(toolbox.sanitizeExportFileName('../my profile'), 'my_profile.yaml');
  assert.equal(toolbox.sanitizeExportFileName('work.yml'), 'work.yml');
});

test('CoreToolboxModel parses ExitProbe and iPerf3 client/server payloads', () => {
  const probe = toolbox.parseExitProbeResult(JSON.stringify({
    'exit-ip': '198.51.100.42',
    'exit-info': {
      status: 'success',
      query: '198.51.100.42',
      country: 'Japan',
      countryCode: 'JP',
      city: 'Tokyo',
      isp: 'Cloudflare',
    },
    outbound: { chains: ['PROXY', 'JP-01'] },
    server: { city: 'Tokyo', country: 'JP', colo: 'NRT' },
    error: '',
  }));
  assert.equal(probe.ok, true);
  assert.equal(probe.exitIp, '198.51.100.42');
  assert.equal(probe.country, 'Japan (JP)');
  assert.equal(probe.city, 'Tokyo');
  assert.equal(probe.isp, 'Cloudflare');
  assert.equal(probe.outboundChain, 'PROXY → JP-01');

  assert.deepEqual(JSON.parse(toolbox.buildIperfClientRequest(' 127.0.0.1 ', 5201, 'tcp', 'bidir', 2, 5)), {
    hosts: ['127.0.0.1'], port: 5201, protocol: 'tcp', direction: 'bidir', parallel: 2, duration: 5, bandwidth: 0,
  });
  const iperf = toolbox.parseIperfClientResult(JSON.stringify({
    direction: 'bidir',
    'upload-result': { bitrate: 120_000_000 },
    'download-result': { bitrate: 340_000_000 },
    error: '',
  }));
  assert.equal(iperf.ok, true);
  assert.equal(iperf.uploadBps, 120_000_000);
  assert.equal(iperf.downloadBps, 340_000_000);

  const srv = toolbox.parseIperfServerInfo(JSON.stringify({ port: 5201, udp: true, error: '' }));
  assert.equal(srv.ok, true);
  assert.equal(srv.port, 5201);
  assert.equal(srv.udp, true);
});

test('CustomRuleModel validates and prepends Mihomo rules into Clash YAML', () => {
  assert.equal(customRules.buildCustomRuleLine('DST-PORT', '99999', 'PROXY').ok, false);
  assert.equal(customRules.buildCustomRuleLine('DOMAIN-SUFFIX', 'bad,comma', 'PROXY').ok, false);

  const r1 = customRules.buildCustomRuleLine('DOMAIN-SUFFIX', 'openai.com', 'PROXY', true);
  assert.equal(r1.ok, true);
  assert.equal(r1.line, 'DOMAIN-SUFFIX,openai.com,PROXY');

  const r2 = customRules.buildCustomRuleLine('IP-CIDR', '10.0.0.0/8', 'DIRECT', true);
  assert.equal(r2.ok, true);
  assert.equal(r2.line, 'IP-CIDR,10.0.0.0/8,DIRECT,no-resolve');

  const yaml = 'mode: rule\nrules:\n  - MATCH,PROXY\n';
  const merged = customRules.prependCustomRuleToYaml(yaml, r1.line);
  assert.match(merged, /rules:\n  - DOMAIN-SUFFIX,openai\.com,PROXY\n  - MATCH,PROXY/);

  const noRules = 'mode: rule\n';
  assert.match(customRules.prependCustomRuleToYaml(noRules, r2.line), /rules:\n  - IP-CIDR,10\.0\.0\.0\/8,DIRECT,no-resolve/);

  assert.equal(customRules.buildQuickRuleForHost('api.openai.com:443', 'PROXY').line, 'DOMAIN-SUFFIX,api.openai.com,PROXY');
  assert.equal(customRules.buildQuickRuleForHost('1.1.1.1', 'DIRECT').line, 'IP-CIDR,1.1.1.1/32,DIRECT,no-resolve');
  assert.equal(customRules.buildQuickRuleForHost('[2606:4700::1]:443', 'REJECT').line, 'IP-CIDR6,2606:4700::1/128,REJECT,no-resolve');

  const sorted = connectionsModel.sortConnectionRows([
    { id: '1', host: 'b.com', upload: 10, download: 50 },
    { id: '2', host: 'a.com', upload: 500, download: 20 },
  ], 'traffic');
  assert.equal(sorted[0].id, '2');
  assert.equal(connectionsModel.sortConnectionRows(sorted, 'download')[0].id, '1');
  assert.equal(connectionsModel.sortConnectionRows(sorted, 'host')[0].host, 'a.com');
});

test('CoreTrafficStatsModel builds requests and parses host/node/rule rankings', () => {
  assert.deepEqual(JSON.parse(trafficStats.buildTrafficStatsRequest(30)), {
    start: '', end: '', top: 30, host: '',
  });
  const parsed = trafficStats.parseTrafficStatsJson(JSON.stringify({
    up: 1000,
    down: 5000,
    'proxy-up': 800,
    'proxy-down': 4200,
    'rule-hits': 42,
    since: '2026-12-24',
    hosts: [{ name: 'api.github.com', up: 500, down: 2500, hits: 10 }],
    nodes: [{ name: 'HK-01', up: 800, down: 4200, hits: 30 }],
    rules: [{ name: 'DOMAIN-SUFFIX,github.com', up: 500, down: 2500, hits: 10 }],
  }));
  assert.equal(parsed.ok, true);
  assert.equal(parsed.ruleHits, 42);
  assert.equal(parsed.hosts[0].total, 3000);
  assert.equal(parsed.nodes[0].name, 'HK-01');
  assert.equal(parsed.rules[0].hits, 10);
});

test('YamlProxySections round-trips advanced DNS and Sniffer YAML blocks safely', () => {
  const base = 'mode: rule\ndns:\n  enable: true\n  enhanced-mode: fake-ip\n  nameserver:\n    - 223.5.5.5\nrules:\n  - MATCH,PROXY\n';
  const dns = yamlSections.parseDnsAdvanced(base);
  assert.equal(dns.enable, true);
  assert.equal(dns.enhancedMode, 'fake-ip');
  assert.deepEqual(dns.nameserver, ['223.5.5.5']);

  dns.enhancedMode = 'redir-host';
  dns.respectRules = true;
  dns.fallback = ['https://1.1.1.1/dns-query'];
  dns.fakeIpFilter = ['*.lan'];
  const withDns = yamlSections.applyDnsAdvanced(base, dns);
  assert.match(withDns, /enhanced-mode: redir-host/);
  assert.match(withDns, /respect-rules: true/);
  assert.match(withDns, /rules:\n  - MATCH,PROXY/);
  const reparsedDns = yamlSections.parseDnsAdvanced(withDns);
  assert.equal(reparsedDns.enhancedMode, 'redir-host');
  assert.equal(reparsedDns.respectRules, true);
  assert.deepEqual(reparsedDns.fallback, ['https://1.1.1.1/dns-query']);

  const sniffer = yamlSections.defaultSnifferConfig();
  sniffer.sniffQuic = false;
  sniffer.skipDomains = ['Mijia Cloud'];
  const withSniffer = yamlSections.applySnifferConfig(withDns, sniffer);
  assert.match(withSniffer, /sniffer:\n  enable: true/);
  const parsedSniffer = yamlSections.parseSnifferConfig(withSniffer);
  assert.equal(parsedSniffer.enable, true);
  assert.equal(parsedSniffer.sniffHttp, true);
  assert.equal(parsedSniffer.sniffTls, true);
  assert.equal(parsedSniffer.sniffQuic, false);
  assert.deepEqual(parsedSniffer.skipDomains, ['Mijia Cloud']);
});

test('CoreToolboxModel parses Age keypair and crypt requests/results', () => {
  const kp = toolbox.parseAgeKeyPairResult(JSON.stringify({
    'public-key': 'age1examplepubkey',
    'secret-key': 'AGE-SECRET-KEY-EXAMPLE',
  }));
  assert.equal(kp.ok, true);
  assert.equal(kp.publicKey, 'age1examplepubkey');

  assert.deepEqual(JSON.parse(toolbox.buildAgeCryptRequest('encrypt', 'hello', [' age1abc '])), {
    mode: 'encrypt', data: 'hello', keys: ['age1abc'],
  });
  const enc = toolbox.parseAgeCryptResult(JSON.stringify({ data: 'age-encryption.org/v1\n...', error: '' }));
  assert.equal(enc.ok, true);
  assert.match(enc.data, /^age-encryption\.org/);
});

test('YamlProxySections round-trips NTP, Hosts, Tunnels, and redacts controller secrets', () => {
  const base = 'mode: rule\nsecret: "super-secret-token"\nrules:\n  - MATCH,PROXY\n';
  const withNtp = yamlSections.applyNtpConfig(base, {
    enable: true, server: 'time.cloudflare.com', port: 123, interval: 60,
  });
  const parsedNtp = yamlSections.parseNtpConfig(withNtp);
  assert.equal(parsedNtp.enable, true);
  assert.equal(parsedNtp.server, 'time.cloudflare.com');
  assert.equal(parsedNtp.interval, 60);

  const withHosts = yamlSections.applyHostsSection(withNtp, [
    { domain: '*.local', value: '127.0.0.1' },
    { domain: 'router.lan', value: '192.168.1.1' },
  ]);
  const parsedHosts = yamlSections.parseHostsSection(withHosts);
  assert.equal(parsedHosts.length, 2);
  assert.equal(parsedHosts[0].domain, '*.local');
  assert.equal(parsedHosts[1].value, '192.168.1.1');

  const withTunnels = yamlSections.applyTunnelsSection(withHosts, [
    { network: 'tcp/udp', address: '127.0.0.1:6553', target: '1.1.1.1:53', proxy: 'PROXY' },
  ]);
  const parsedTunnels = yamlSections.parseTunnelsSection(withTunnels);
  assert.equal(parsedTunnels.length, 1);
  assert.equal(parsedTunnels[0].address, '127.0.0.1:6553');
  assert.equal(parsedTunnels[0].proxy, 'PROXY');

  const redacted = yamlSections.redactSecretsInYaml(withTunnels);
  assert.ok(!redacted.includes('super-secret-token'));
  assert.match(redacted, /secret:\s*"<redacted>"/);
});

test('MediaUnlockModel classifies AI and streaming unlock responses accurately', () => {
  assert.equal(mediaUnlock.parseCloudflareTraceLoc('fl=12\nloc=JP\ntls=TLSv1.3\n'), 'JP');
  const specs = mediaUnlock.MEDIA_PLATFORM_SPECS;
  const openai = specs.find((s) => s.id === 'openai');
  const netflix = specs.find((s) => s.id === 'netflix');
  const youtube = specs.find((s) => s.id === 'youtube');

  const okAi = mediaUnlock.classifyMediaProbe(openai, 200, 'loc=US\n', 45);
  assert.equal(okAi.status, 'unlocked');
  assert.equal(okAi.region, 'US');

  const blockedAi = mediaUnlock.classifyMediaProbe(openai, 200, 'loc=HK\n', 30);
  assert.equal(blockedAi.status, 'blocked');

  const nfOrig = mediaUnlock.classifyMediaProbe(netflix, 404, '', 80);
  assert.equal(nfOrig.status, 'originals');

  const ytOk = mediaUnlock.classifyMediaProbe(youtube, 200, '{"GL":"JP"} YouTube Premium', 55);
  assert.equal(ytOk.status, 'unlocked');
  assert.equal(ytOk.region, 'JP');
});

test('ProxyBackupModel round-trips full backup bundle and filters invalid URLs', () => {
  const raw = proxyBackup.serializeProxyBackup(
    { quickResponse: false, closeOnSwitch: true, onlyStatisticsProxy: true, delayHistory: true, testUrl: 'https://cp.cloudflare.com/generate_204' },
    { mode: 'block', bundles: ['com.example.game'] },
    [
      { name: 'main', url: 'https://sub.example.com/a', content: 'mode: rule\n', active: true },
      { name: 'badurl', url: 'file:///etc/passwd', content: 'mode: direct\n', active: false },
    ],
    1700000000000
  );
  const parsed = proxyBackup.parseProxyBackupJson(raw);
  assert.equal(parsed.ok, true);
  assert.equal(parsed.bundle.proxyPrefs.quickResponse, false);
  assert.equal(parsed.bundle.appFilter.mode, 'block');
  assert.deepEqual(parsed.bundle.appFilter.bundles, ['com.example.game']);
  assert.equal(parsed.bundle.profiles.length, 2);
  assert.equal(parsed.bundle.profiles[0].url, 'https://sub.example.com/a');
  assert.equal(parsed.bundle.profiles[1].url, '');
});

test('ProfileMergeModel merges flow and block proxies from multiple YAML profiles', () => {
  const p1 = 'proxies:\n  - {"name":"HK-01","type":"ss","server":"1.1.1.1","port":443}\n';
  const p2 = 'proxies:\n  - name: HK-01\n    type: trojan\n    server: 2.2.2.2\n    port: 443\n';
  const merged = profileMerge.mergeProfileYamls([
    { name: 'SubA', content: p1 },
    { name: 'SubB', content: p2 },
  ]);
  assert.equal(merged.ok, true);
  assert.equal(merged.nodeCount, 2);
  assert.equal(merged.sourceCount, 2);
  assert.match(merged.yaml, /\[SubA\] HK-01/);
  assert.match(merged.yaml, /\[SubB\] HK-01/);
  assert.match(merged.yaml, /name: "源·SubA"/);
  assert.match(merged.yaml, /name: "AUTO"/);
});

test('YamlProxySections handles proxy authentication and redacts passwords; DelayHistoryUsage parses cleanly', () => {
  const base = 'mode: rule\n';
  const withAuth = yamlSections.applyAuthSection(base, [{ username: 'admin', password: 'pw123' }]);
  const parsed = yamlSections.parseAuthSection(withAuth);
  assert.equal(parsed.length, 1);
  assert.equal(parsed[0].username, 'admin');
  assert.equal(parsed[0].password, 'pw123');
  const redacted = yamlSections.redactSecretsInYaml(withAuth);
  assert.ok(!redacted.includes('pw123'));
  assert.match(redacted, /admin:<redacted>/);

  const usage = toolbox.parseDelayHistoryUsageJson(JSON.stringify({ size: 65536, points: 128 }));
  assert.equal(usage.sizeBytes, 65536);
  assert.equal(usage.points, 128);

  const histReq = JSON.parse(toolbox.buildDelayHistoryRequest('HK-01', 'https://cp.cloudflare.com/generate_204', ['HK-01', 'JP-01']));
  assert.equal(histReq.name, 'HK-01');
  assert.equal(histReq.members.length, 2);
  const hist = toolbox.parseDelayHistoryJson(JSON.stringify({
    points: [[1, 40, 42, 45]],
    stats: { samples: 10, tests: 12, availability: 0.92, median: 44, swing: 12, 'spike-rate': 0.05, score: 89 },
    rank: 1,
    'rank-total': 5,
  }));
  assert.equal(hist.ok, true);
  assert.equal(hist.score, 89);
  assert.equal(hist.availabilityPct, 92);
  assert.equal(hist.rank, 1);

  assert.deepEqual(JSON.parse(toolbox.buildTestNodeRequest({ name: 'N1', type: 'ss' }, '')), {
    proxy: { name: 'N1', type: 'ss' }, dialer: '',
  });
  const check = toolbox.parseTestNodeResult(JSON.stringify({ delay: 78, error: '' }));
  assert.equal(check.ok, true);
  assert.equal(check.delayMs, 78);
  assert.deepEqual(JSON.parse(toolbox.buildSideLoadProviderRequest('p1', 'proxies: []')), {
    providerName: 'p1', data: 'proxies: []',
  });
});

test('DeepLink accepts console?focus=logs, toolbox, resources, stats, sniffer, and network', () => {
  for (const focus of ['logs', 'toolbox', 'resources', 'stats', 'sniffer', 'network']) {
    const t = deeplink.parseDeepLink(`aquascope://console?focus=${focus}`);
    assert.equal(t.ok, true);
    assert.equal(t.page, 'mihomo/pages/MihomoIndex');
    assert.equal(t.focus, focus);
  }
});

test('ProfileStore.renameProfile renames safely and rejects path traversal names', () => {
  const io = memProfileIo();
  const dir = '/app/files';
  const saved = profiles.saveProfile(io, dir, {
    name: 'old-name',
    url: 'https://sub.example.com/a',
    content: 'mode: rule\nrules:\n  - MATCH,DIRECT\n',
    now: 1000,
  });
  assert.equal(saved.ok, true);

  assert.equal(profiles.renameProfile(io, dir, saved.record.id, '../bad').ok, false);
  assert.equal(profiles.renameProfile(io, dir, saved.record.id, '   ').ok, false);
  assert.equal(profiles.renameProfile(io, dir, 'missing-id', 'ok-name').ok, false);

  const renamed = profiles.renameProfile(io, dir, saved.record.id, 'Work-Primary', 2000);
  assert.equal(renamed.ok, true);
  assert.equal(renamed.record.name, 'Work-Primary');
  assert.equal(renamed.record.updatedAt, 2000);
  const idx = profiles.loadProfileIndex(io, dir);
  assert.equal(idx.items[0].name, 'Work-Primary');
  assert.equal(idx.items[0].url, 'https://sub.example.com/a');
});

test('CustomRuleModel parses top-level YAML rules and removes rule by index without touching other blocks', () => {
  const yaml = [
    'mode: rule',
    'rules:',
    "  - 'DOMAIN-SUFFIX,openai.com,PROXY'",
    '  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve',
    '  - MATCH,PROXY',
    'dns:',
    '  enable: true',
    '  nameserver:',
    '    - 223.5.5.5',
  ].join('\n');

  const parsed = customRules.parseYamlRules(yaml);
  assert.deepEqual(parsed, [
    'DOMAIN-SUFFIX,openai.com,PROXY',
    'IP-CIDR,10.0.0.0/8,DIRECT,no-resolve',
    'MATCH,PROXY',
  ]);

  const removed = customRules.removeYamlRuleAt(yaml, 1);
  assert.deepEqual(customRules.parseYamlRules(removed), [
    'DOMAIN-SUFFIX,openai.com,PROXY',
    'MATCH,PROXY',
  ]);
  assert.ok(removed.includes('    - 223.5.5.5'));
  assert.equal(customRules.removeYamlRuleAt(yaml, 99), yaml);
});

test('ConnectionsModel.parseRequestsArray parses kernel tracked requests newest-first', () => {
  const raw = JSON.stringify([
    { id: 'r1', metadata: { host: 'first.example.com', network: 'tcp', type: 'TUN' }, upload: 10, download: 20, chains: ['PROXY'], rule: 'MATCH' },
    { id: 'r2', metadata: { host: 'second.example.com', network: 'udp', type: 'TUN' }, upload: 30, download: 40, chains: ['DIRECT'], rule: 'GEOIP' },
  ]);
  const rows = connectionsModel.parseRequestsArray(raw, Date.now(), 50);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].id, 'r2');
  assert.equal(rows[0].host, 'second.example.com');
  assert.equal(rows[1].id, 'r1');
  assert.deepEqual(connectionsModel.parseRequestsArray('not-json', Date.now()), []);
});

test('CoreToolboxModel parses Speedtest server list, embeds selected server and builds Age decrypt request', () => {
  assert.deepEqual(JSON.parse(toolbox.buildSpeedTestServersRequest('DIRECT', 'tokyo')), {
    proxy: 'DIRECT',
    search: 'tokyo',
  });
  const servers = toolbox.parseSpeedTestServersJson(JSON.stringify([
    { host: 'speed.jp.example.com:8080', name: 'Tokyo', cc: 'JP', sponsor: 'ISP-JP', latency: 18.4 },
    { host: '', name: 'Broken' },
  ]));
  assert.equal(servers.length, 1);
  assert.equal(servers[0].host, 'speed.jp.example.com:8080');
  assert.equal(servers[0].latencyMs, 18);
  assert.match(servers[0].label, /ISP-JP.*18ms/);

  const req = JSON.parse(toolbox.buildSpeedTestRequest('speedtest', 'h2', 10, 4, '', servers[0]));
  assert.equal(req.provider, 'speedtest');
  assert.equal(req.server.host, 'speed.jp.example.com:8080');

  const ageReq = JSON.parse(toolbox.buildDecryptAgeConfigRequest('-----BEGIN AGE ENCRYPTED FILE-----', 'AGE-SECRET-KEY-1TEST'));
  assert.equal(ageReq['age-secret-key'], 'AGE-SECRET-KEY-1TEST');
});

test('YamlProxySections round-trips TUN settings with MTU clamping and DeepLink accepts focus=tun', () => {
  const base = 'mode: rule\nrules:\n  - MATCH,PROXY\n';
  const updated = yamlSections.applyTunSection(base, {
    enable: true,
    stack: 'mixed',
    mtu: 9000,
    autoRoute: true,
    strictRoute: true,
    autoDetectInterface: true,
    disableIcmpForwarding: true,
    dnsHijack: ['any:53', 'tcp://any:53'],
    routeExcludeAddress: ['192.168.0.0/16', '10.0.0.0/8'],
  });
  const parsed = yamlSections.parseTunSection(updated);
  assert.equal(parsed.enable, true);
  assert.equal(parsed.stack, 'mixed');
  assert.equal(parsed.mtu, 1500);
  assert.equal(parsed.strictRoute, true);
  assert.equal(parsed.disableIcmpForwarding, true);
  assert.deepEqual(parsed.routeExcludeAddress, ['192.168.0.0/16', '10.0.0.0/8']);
  assert.ok(updated.includes('MATCH,PROXY'));

  const clampedLow = yamlSections.parseTunSection(yamlSections.applyTunSection(base, {
    enable: true,
    stack: 'invalid',
    mtu: 100,
    autoRoute: false,
    strictRoute: false,
    autoDetectInterface: false,
    disableIcmpForwarding: false,
    dnsHijack: [],
    routeExcludeAddress: [],
  }));
  assert.equal(clampedLow.stack, 'gvisor');
  assert.equal(clampedLow.mtu, 576);
  assert.deepEqual(clampedLow.dnsHijack, ['any:53', 'tcp://any:53']);

  const link = deeplink.parseDeepLink('aquascope://console?focus=tun');
  assert.equal(link.ok, true);
  assert.equal(link.focus, 'tun');
});

test('Subscription parses Subscription-Userinfo traffic quota and ProfileStore persists it', () => {
  const info = subscription.parseSubscriptionUserInfo('upload=1073741824; download=2147483648; total=10737418240; expire=1798761600');
  assert.ok(info);
  assert.equal(info.upload, 1073741824);
  assert.equal(info.download, 2147483648);
  assert.equal(info.total, 10737418240);
  assert.equal(subscription.subscriptionUsedPercent(info), 30);
  const label = subscription.formatSubscriptionQuota(info);
  assert.match(label, /3\.0 GB \/ 10\.0 GB/);
  assert.match(label, /到期 202\d-\d\d-\d\d/);
  assert.equal(subscription.parseSubscriptionUserInfo(''), undefined);

  const io = memProfileIo();
  const dir = '/app/files';
  const saved = profiles.saveProfile(io, dir, {
    name: 'quota-sub',
    url: 'https://sub.example.com/clash',
    content: 'mode: rule\nrules:\n  - MATCH,PROXY\n',
    userInfo: info,
    now: 3000,
  });
  assert.equal(saved.ok, true);
  const loaded = profiles.loadProfileIndex(io, dir);
  assert.equal(loaded.items[0].userInfo.total, 10737418240);
  assert.equal(loaded.items[0].userInfo.download, 2147483648);

  assert.equal(subscription.parseContentDispositionName("attachment; filename*=UTF-8''%E9%A6%99%E6%B8%AF%E4%B8%93%E7%BA%BF.yaml"), '香港专线');
  assert.equal(subscription.parseContentDispositionName('attachment; filename="Cloud-Pro.yml"'), 'Cloud-Pro');
  assert.equal(subscription.parseContentDispositionName('attachment; filename="../etc/passwd"'), '');
  assert.equal(subscription.parseUpdateIntervalHours('24'), 24);
  assert.equal(subscription.parseUpdateIntervalHours('9999'), 720);
  assert.equal(subscription.parseUpdateIntervalHours('bad'), 0);
});
