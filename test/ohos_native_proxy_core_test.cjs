// Pure Node tests for Aquascope's native HarmonyOS proxy core modules.
const test = require('node:test');
const assert = require('node:assert/strict');
const { fixture, deferred, tick } = require('./support/ohos_runtime.cjs');

const fx = fixture();
const core = fx.load('../mihomo/core/CoreManager');
const vpn = fx.load('../vpnability/AquascopeVpnAbility');
const monitor = fx.load('../mihomo/core/NetworkMonitor');
const guard = fx.load('../mihomo/data/ImportGuard');
const subscription = fx.load('../mihomo/data/Subscription');

test('formatTunBridgePath encodes 16 bytes as @aquascope_tun_<32hex>', () => {
  const bytes = [0x00, 0x01, 0x0a, 0x0f, 0x10, 0x7f, 0x80, 0xff, 0xaa, 0x55,
    0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc];
  assert.equal(core.formatTunBridgePath(bytes), '@aquascope_tun_00010a0f107f80ffaa55123456789abc');
  assert.equal(core.formatTunBridgePath([]), '@aquascope_tun_00000000000000000000000000000000');
  assert.match(core.generateTunBridgePath(), /^@aquascope_tun_[0-9a-f]{32}$/);
});

test('parseCoreEventFrame splits Go ActionResult header\\npayload frames', () => {
  const header = '{"id":"act_1","method":"setupConfig","code":0,"raw":false}';
  const payload = '{"message":"","global":""}';
  const parsed = core.parseCoreEventFrame(`${header}\n${payload}`);
  assert.deepEqual(parsed, {
    id: 'act_1',
    method: 'setupConfig',
    code: 0,
    payload: payload,
  });

  const message = core.parseCoreEventFrame(
    '{"id":"","method":"message","code":0}\n{"type":"TUN_CREATED","data":{"fd":42}}'
  );
  assert.equal(message.method, 'message');
  assert.equal(message.id, '');
  assert.deepEqual(JSON.parse(message.payload), { type: 'TUN_CREATED', data: { fd: 42 } });
});

test('parseCoreEventFrame handles quickStart unframed JSON and init error', () => {
  const setup = '{"message":"","global":""}';
  const parsed = core.parseCoreEventFrame(setup);
  assert.equal(parsed.method, 'quickStart');
  assert.equal(parsed.id, '');
  assert.equal(parsed.code, 0);
  assert.equal(parsed.payload, setup);

  const failed = core.parseCoreEventFrame('init error');
  assert.equal(failed.method, 'quickStart');
  assert.equal(failed.code, -1);
  assert.equal(failed.payload, 'init error');
});

test('prepareMainCoreYaml substitutes secrets, disables YAML tun and removes file-descriptor', () => {
  const template = [
    'mixed-port: 7890',
    'secret: "__SECRET__"',
    'tun:',
    '  enable: true',
    '  stack: gvisor',
    '  mtu: 1400',
    '  file-descriptor: __TUN_FD__',
    '  auto-route: false',
    'rules:',
    '  - MATCH,DIRECT',
    ''
  ].join('\n');
  const yaml = core.prepareMainCoreYaml(template, 'test-secret', 9090);
  assert.ok(!yaml.includes('__SECRET__'));
  assert.ok(!yaml.includes('__TUN_FD__'));
  assert.ok(!/^\s*file-descriptor:/m.test(yaml));
  assert.match(yaml, /tun:\n  enable: false\n  stack: gvisor/);
  assert.match(yaml, /secret: "test-secret"/);

  const minimal = core.prepareMainCoreYaml('tun:\n  enable: true\n  stack: gvisor\n', 's3cret', 19090);
  assert.match(minimal, /^external-controller: 127\.0\.0\.1:19090/);
  assert.ok(minimal.includes('secret: "s3cret"'));
  assert.match(minimal, /tun:\n  enable: false/);
});

test('parseCidr validates families, prefixes and malformed entries', () => {
  assert.deepEqual(vpn.parseCidr('198.51.100.1/30', 30), {
    address: '198.51.100.1', prefixLength: 30, family: 1,
  });
  assert.deepEqual(vpn.parseCidr('10.0.0.0/8', 24), {
    address: '10.0.0.0', prefixLength: 8, family: 1,
  });
  assert.deepEqual(vpn.parseCidr('fdfe:dcba:9876::1/126', 126), {
    address: 'fdfe:dcba:9876::1', prefixLength: 126, family: 2,
  });
  assert.deepEqual(vpn.parseCidr('198.51.100.1', 30), {
    address: '198.51.100.1', prefixLength: 30, family: 1,
  });
  assert.deepEqual(vpn.parseCidr('198.51.100.1/99', 30), {
    address: '198.51.100.1', prefixLength: 30, family: 1,
  });
  assert.equal(vpn.parseCidr('', 30), null);
  assert.equal(vpn.parseCidr('localhost/24', 24), null);
  assert.equal(vpn.parseCidr('10.0.0.0/abc', 24), null);
});

test('assembleVpnConfig applies IPv4 defaults, MTU clamp and self exclusion', () => {
  const config = vpn.assembleVpnConfig({});
  assert.equal(config.addresses.length, 1);
  assert.deepEqual(config.addresses[0], {
    address: { address: '198.51.100.1', family: 1 },
    prefixLength: 30,
  });
  assert.equal(config.routes.length, 1);
  assert.equal(config.routes[0].destination.address.address, '0.0.0.0');
  assert.equal(config.routes[0].destination.prefixLength, 0);
  assert.equal(config.routes[0].gateway.address, '198.51.100.1');
  assert.equal(config.routes[0].isDefaultRoute, true);
  assert.deepEqual(config.dnsAddresses, ['198.51.100.2']);
  assert.equal(config.mtu, 1500);
  assert.equal(config.isIPv4Accepted, true);
  assert.equal(config.isIPv6Accepted, false);
  assert.deepEqual(config.blockedApplications, ['com.aquascope.app']);
  assert.equal(config.trustedApplications, undefined);

  for (const mtu of [9000, 575, 0, 1501]) {
    assert.equal(vpn.assembleVpnConfig({ mtu }).mtu, 1500);
  }
  assert.equal(vpn.assembleVpnConfig({ mtu: 576 }).mtu, 576);
  assert.equal(vpn.assembleVpnConfig({ mtu: 1500 }).mtu, 1500);
  assert.equal(vpn.assembleVpnConfig({ mtu: 1400 }).mtu, 1400);
});

test('assembleVpnConfig enables IPv6 only when explicitly configured and builds routes', () => {
  const config = vpn.assembleVpnConfig({
    ipv4Address: '10.10.0.1/24',
    ipv6Address: 'fdfe:dcba:9876::1/126',
    routeAddress: ['10.0.0.0/8', 'bad-entry', '2001:db8::/32'],
    dnsServerAddress: '198.51.100.9',
  });
  assert.equal(config.addresses.length, 2);
  assert.equal(config.addresses[1].address.family, 2);
  assert.equal(config.addresses[1].prefixLength, 126);
  assert.equal(config.routes.length, 2);
  assert.equal(config.routes[0].destination.address.address, '10.0.0.0');
  assert.equal(config.routes[0].gateway.address, '10.10.0.1');
  assert.equal(config.routes[0].isDefaultRoute, false);
  assert.equal(config.routes[1].destination.address.address, '2001:db8::');
  assert.equal(config.routes[1].gateway.address, 'fdfe:dcba:9876::1');
  assert.equal(config.isIPv6Accepted, true);
  assert.deepEqual(config.dnsAddresses, ['198.51.100.9']);

  const invalidV6 = vpn.assembleVpnConfig({ ipv6Address: '198.51.100.1/30' });
  assert.equal(invalidV6.addresses.length, 1);
  assert.equal(invalidV6.isIPv6Accepted, false);
});

test('assembleVpnConfig maps per-app access control and always protects itself', () => {
  const allow = vpn.assembleVpnConfig({
    accessControl: {
      enable: true, mode: 'acceptSelected',
      acceptList: ['com.example.a', 'com.aquascope.app'], rejectList: [],
    },
  });
  assert.deepEqual(allow.trustedApplications, ['com.example.a']);
  assert.equal(allow.blockedApplications, undefined);

  const allowSelfOnly = vpn.assembleVpnConfig({
    accessControl: {
      enable: true, mode: 'acceptSelected',
      acceptList: ['com.aquascope.app'], rejectList: [],
    },
  });
  assert.equal(allowSelfOnly.trustedApplications, undefined);
  assert.deepEqual(allowSelfOnly.blockedApplications, ['com.aquascope.app']);

  const block = vpn.assembleVpnConfig({
    accessControl: {
      enable: true, mode: 'rejectSelected',
      acceptList: [], rejectList: ['com.example.b'],
    },
  });
  assert.deepEqual(block.blockedApplications, ['com.example.b', 'com.aquascope.app']);

  const blockAlready = vpn.assembleVpnConfig({
    accessControl: {
      enable: true, mode: 'rejectSelected',
      acceptList: [], rejectList: ['com.aquascope.app'],
    },
  });
  assert.deepEqual(blockAlready.blockedApplications, ['com.aquascope.app']);

  const disabled = vpn.assembleVpnConfig({ accessControl: { enable: false, mode: 'acceptSelected' } });
  assert.deepEqual(disabled.blockedApplications, ['com.aquascope.app']);
});

test('NetworkMonitor helpers filter vNIC interfaces and loopback DNS', () => {
  assert.equal(monitor.isVnicInterfaceOrAddress('vpn-tun', []), true);
  assert.equal(monitor.isVnicInterfaceOrAddress('tun0', []), true);
  assert.equal(monitor.isVnicInterfaceOrAddress('wlan0', ['198.51.100.1']), true);
  assert.equal(monitor.isVnicInterfaceOrAddress('wlan0', ['fdfe:dcba:9876::1']), true);
  assert.equal(monitor.isVnicInterfaceOrAddress('wlan0', ['172.19.0.1']), true);
  assert.equal(monitor.isVnicInterfaceOrAddress('wlan0', ['192.168.1.20']), false);

  assert.equal(monitor.formatSystemDnsEntry('192.168.1.1', 1), '192.168.1.1:53');
  assert.equal(monitor.formatSystemDnsEntry('2400:3200::1', 2), '[2400:3200::1]:53');
  assert.equal(monitor.formatSystemDnsEntry('2400:3200::1'), '[2400:3200::1]:53');
  for (const skipped of ['', '127.0.0.1', '::1', '198.51.100.2', 'fdfe:dcba:9876::1']) {
    assert.equal(monitor.formatSystemDnsEntry(skipped), '');
  }
  assert.equal(monitor.stripDnsPort('[2400:3200::1]:53'), '2400:3200::1');
  assert.equal(monitor.stripDnsPort('223.5.5.5:53'), '223.5.5.5');
});

test('NetworkMonitor deduplicates concurrent start() registrations', () => {
  const f = fixture();
  let createCount = 0;
  let registerCb = null;
  f.stubs['@kit.NetworkKit'].connection = {
    NetCap: { NET_CAPABILITY_INTERNET: 12, NET_CAPABILITY_NOT_VPN: 15 },
    NetBearType: { BEARER_CELLULAR: 0, BEARER_WIFI: 1, BEARER_BLUETOOTH: 2, BEARER_ETHERNET: 3 },
    createNetConnection: () => {
      createCount++;
      return {
        on: () => {},
        register: (cb) => { registerCb = cb; },
        unregister: () => {},
      };
    },
    getAllNets: async () => [],
  };
  const { NetworkMonitor } = f.load('../mihomo/core/NetworkMonitor');
  const mon = NetworkMonitor.getInstance();
  mon.start();
  mon.start();
  assert.equal(createCount, 1);
  registerCb(null);
  mon.start();
  assert.equal(createCount, 1);
  mon.stop();
});

test('ImportGuard whitelists http/https, redacts URLs and blocks traversal names', () => {
  const https = guard.validateImportUrl(' https://user:pass@example.com/sub?token=secret#frag ');
  assert.equal(https.ok, true);
  assert.equal(https.normalized, 'https://user:pass@example.com/sub?token=secret#frag');
  assert.equal(https.redacted, 'https://example.com');

  assert.equal(guard.validateImportUrl('http://example.com/sub').ok, true);
  assert.equal(guard.validateImportUrl('http://example.com/sub', true).ok, false);
  assert.equal(guard.validateImportUrl('https://example.com/sub', true).ok, true);
  for (const bad of ['', 'file:///etc/passwd', 'javascript:alert(1)', 'data:text/plain,x',
    'https://', 'https://foo..bar/x', 'https://example.com/a\nb', `https://example.com/${'a'.repeat(4100)}`]) {
    assert.equal(guard.validateImportUrl(bad).ok, false, bad);
  }
  assert.equal(guard.redactUrlForLog('https://u:p@host:8443/path?q=secret'), 'https://host:8443');
  assert.equal(guard.redactUrlForLog('not a url'), '<redacted-uri>');

  assert.equal(guard.validateSafeFileName('  main.yaml  '), '');
  for (const bad of ['', '.', '..', '../a', 'a/../b', 'a/b', 'a\\b', 'C:evil', 'a..b', 'a'.repeat(129), 'x\nq']) {
    assert.notEqual(guard.validateSafeFileName(bad), '', JSON.stringify(bad));
  }
});

test('Subscription import rejects unsafe names/URLs and HTML bodies before kernel reload', async () => {
  const io = {
    exists: () => false,
    readText: () => '',
    writeText: () => {},
    rename: () => {},
    remove: () => {},
  };
  const reload = async () => ({ ok: true, error: '', status: 0 });
  const rejectedName = await subscription.updateFromSubscription(
    async () => ({ ok: true, status: 200, error: '', text: 'mixed-port: 7890\n' }),
    io, '/data', '../main.yaml', 'https://example.com/sub', reload
  );
  assert.equal(rejectedName.ok, false);
  assert.match(rejectedName.error, /路径|文件名/);

  const rejectedUrl = await subscription.updateFromSubscription(
    async () => ({ ok: true, status: 200, error: '', text: 'mixed-port: 7890\n' }),
    io, '/data', 'main.yaml', 'file:///etc/passwd', reload
  );
  assert.equal(rejectedUrl.ok, false);
});

test('VpnManager rejects START_FAILED, stops stale extension, and degrades smartStop', async () => {
  const f = fixture();
  const stopCalls = [];
  let subscribedCb = null;
  f.stubs['@kit.BasicServicesKit'].commonEventManager = {
    createSubscriber: async (info) => ({ events: info.events, bundle: info.publisherBundleName }),
    subscribe: (sub, cb) => {
      if (sub.events.includes('com.aquascope.app.VPN_START_FAILED')) {
        subscribedCb = cb;
      }
    },
    unsubscribe: () => {},
  };
  f.stubs['@kit.NetworkKit'].vpnExtension.startVpnExtensionAbility = async (want) => {
    assert.equal(want.abilityName, 'AquascopeVpnAbility');
    assert.equal(want.bundleName, 'com.aquascope.app');
    queueMicrotask(() => {
      subscribedCb(null, { event: 'com.aquascope.app.VPN_START_FAILED', code: -1, data: 'user denied' });
    });
  };
  f.stubs['@kit.NetworkKit'].vpnExtension.stopVpnExtensionAbility = async (want) => {
    stopCalls.push(want.abilityName);
  };
  const { VpnManager } = f.load('../mihomo/core/VpnManager');
  const mgr = VpnManager.getInstance();
  assert.equal(mgr.smartStopSupported(), false);
  const ctx = { abilityInfo: { bundleName: 'com.aquascope.app' } };
  await assert.rejects(
    () => mgr.startVpn(ctx, '{}', '@aquascope_tun_0123456789abcdef0123456789abcdef'),
    /user denied/
  );
  assert.deepEqual(stopCalls, ['AquascopeVpnAbility']);
  assert.equal(mgr.isRunning(), false);
});

test('CoreManager deduplicates concurrent startVpn calls and orders stopTun before stopVpn', async () => {
  const f = fixture();
  const events = [];
  const vpnStartDeferred = deferred();
  let coreEventCb = null;
  let vpnRunning = false;
  let vpnStateCb = null;
  const files = new Map();

  f.stubs['@ohos.file.fs'] = { default: {
    OpenMode: { READ_WRITE: 2, CREATE: 64, TRUNC: 512 },
    accessSync: (p) => files.has(p),
    mkdirSync: () => {},
    openSync: (p) => ({ fd: p }),
    writeSync: (fd, text) => { files.set(fd, text); },
    closeSync: () => {},
    readTextSync: (p) => files.get(p) ?? '',
    unlinkSync: (p) => { files.delete(p); },
  } };
  f.stubs['libentry.so'].default = {
    isCoreAvailable: () => true,
    getCoreLoadError: () => '',
    onCoreEvent: (cb) => { coreEventCb = cb; return true; },
    offCoreEvent: () => { coreEventCb = null; events.push('offCoreEvent'); return true; },
    quickStart: () => {
      events.push('quickStart');
      queueMicrotask(() => coreEventCb('{"message":"","global":""}'));
      return true;
    },
    startListener: () => { events.push('startListener'); return true; },
    stopListener: () => { events.push('stopListener'); return true; },
    getAndroidVpnOptions: () => JSON.stringify({ enable: true, mtu: 1500, dnsServerAddress: '198.51.100.2' }),
    listenTunBridge: (sockPath) => {
      events.push(['listenTunBridge', sockPath]);
      return 0;
    },
    updateDns: (dns) => { events.push(['updateDns', dns]); return true; },
    networkChanged: () => true,
    stopTun: () => { events.push('stopTun'); return true; },
  };
  f.stubs['./MihomoController'] = { CONTROLLER_ENDPOINT_PORT: 9090, loadControllerSecret: async () => 's'.repeat(32) };
  f.stubs['./RawConfig'] = { loadKernelConfig: async () => ({ text: 'mixed-port: 7890\nrules:\n  - MATCH,DIRECT\n', source: 'rawfile' }) };
  f.stubs['./KeepAliveManager'] = {
    KeepAliveManager: {
      getInstance: () => ({
        start: async () => { events.push('keepAlive.start'); return ['taskKeeping']; },
        stop: async () => { events.push('keepAlive.stop'); },
      }),
    },
  };
  f.stubs['./NetworkMonitor'] = {
    NetworkMonitor: {
      getInstance: () => ({
        addListener: () => {},
        removeListener: () => {},
        start: () => {},
        stop: () => {},
        getSystemDns: async () => '223.5.5.5:53',
        getNetworkInfo: async () => ({ type: 'Wi-Fi', interface: 'wlan0', ip: '192.168.1.10', gateway: '192.168.1.1', dns: ['223.5.5.5'] }),
      }),
    },
  };
  f.stubs['./VpnManager'] = {
    VpnManager: {
      getInstance: () => ({
        isRunning: () => vpnRunning,
        onRunStateChanged: (cb) => { vpnStateCb = cb; },
        startVpn: async (_ctx, _cfg, sockPath) => {
          events.push(['vpnManager.startVpn', sockPath]);
          const fd = await vpnStartDeferred.promise;
          vpnRunning = true;
          return fd;
        },
        stopVpn: async () => { vpnRunning = false; events.push('vpnManager.stopVpn'); },
        detach: () => { events.push('vpnManager.detach'); },
      }),
    },
  };
  f.stubs['../data/VpnAppFilterStore'] = { loadVpnAppFilter: async () => ({ mode: 'off', bundles: [] }) };
  f.stubs['../data/MitmRoutes'] = {
    loadMitmPrefs: async () => ({ enabled: false, scriptsEnabled: false, upstream: '', rejectQuic: false, chainKernel: false }),
    applyMitmRoutes: (text) => ({ text, applied: false, reason: 'disabled' }),
    MITM_BYPASS_UPSTREAM: 'http://127.0.0.1:7892',
  };
  f.stubs['../data/ModuleStore'] = { loadModules: () => [], moduleDir: () => '/m' };
  f.stubs['../data/LegacyRules'] = { collectLegacySources: () => ({ ok: false }), DeviceLegacyRuleIo: class {} };

  const { CoreManager } = f.load('../mihomo/core/CoreManager');
  const mgr = CoreManager.getInstance();
  const ctx = { filesDir: '/app/files', abilityInfo: { bundleName: 'com.aquascope.app' } };

  const p1 = mgr.startVpn(ctx);
  const p2 = mgr.startVpn(ctx);
  assert.strictEqual(p1, p2, 'concurrent startVpn must reuse the exact in-flight Promise');
  await tick();
  await tick();
  vpnStartDeferred.resolve(21);
  const [fd1, fd2] = await Promise.all([p1, p2]);
  assert.equal(fd1, 21);
  assert.equal(fd2, 21);
  const listenCalls = events.filter((e) => Array.isArray(e) && e[0] === 'listenTunBridge');
  assert.equal(listenCalls.length, 1);
  assert.match(listenCalls[0][1], /^@aquascope_tun_[0-9a-f]{32}$/);

  const netInfo = await mgr.getNetworkInfo();
  assert.equal(netInfo.type, 'Wi-Fi');
  assert.deepEqual(netInfo.dns, ['223.5.5.5']);

  // Stop ordering: stopTun MUST happen before vpnManager.stopVpn
  events.length = 0;
  await mgr.stopVpn(ctx);
  const stopTunIdx = events.indexOf('stopTun');
  const stopVpnIdx = events.indexOf('vpnManager.stopVpn');
  assert.ok(stopTunIdx >= 0 && stopVpnIdx > stopTunIdx, `expected stopTun before stopVpn, got ${JSON.stringify(events)}`);

  // Simulate external STOP callback while tunnel active
  mgr.shutdown(ctx);
  assert.ok(events.includes('offCoreEvent'));
  assert.ok(typeof vpnStateCb === 'function');
});
