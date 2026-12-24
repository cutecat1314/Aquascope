/**
 * Pure-ArkTS YAML readers & writers for Clash/Mihomo `dns:` (full advanced fields)
 * and `sniffer:` sections. Rewrites only the target top-level block so proxies,
 * proxy-groups, rules, and tun blocks stay byte-for-byte intact.
 */

export interface DnsAdvancedConfig {
  enable: boolean;
  enhancedMode: string;
  ipv6: boolean;
  respectRules: boolean;
  fakeIpRange: string;
  defaultNameserver: string[];
  nameserver: string[];
  fallback: string[];
  fakeIpFilter: string[];
}

export interface SnifferConfig {
  enable: boolean;
  forceDnsMapping: boolean;
  parsePureIp: boolean;
  overrideDestination: boolean;
  sniffHttp: boolean;
  sniffTls: boolean;
  sniffQuic: boolean;
  skipDomains: string[];
}

export function defaultDnsAdvancedConfig(): DnsAdvancedConfig {
  return {
    enable: true,
    enhancedMode: 'fake-ip',
    ipv6: false,
    respectRules: false,
    fakeIpRange: '198.18.0.1/16',
    defaultNameserver: ['223.5.5.5', '119.29.29.29'],
    nameserver: ['https://dns.alidns.com/dns-query', 'https://doh.pub/dns-query'],
    fallback: [],
    fakeIpFilter: ['*.lan', '+.stun.*.*', 'time.*.com']
  };
}

export function defaultSnifferConfig(): SnifferConfig {
  return {
    enable: true,
    forceDnsMapping: true,
    parsePureIp: true,
    overrideDestination: true,
    sniffHttp: true,
    sniffTls: true,
    sniffQuic: true,
    skipDomains: ['Mijia Cloud', '+.push.apple.com']
  };
}

function isTopLevelKey(line: string): boolean {
  return line.length > 0 && line[0] !== ' ' && line[0] !== '\t' && line[0] !== '-' && line[0] !== '#';
}

function findSectionRange(rows: string[], key: string): number[] {
  const target = `${key}:`;
  let start = -1;
  for (let i = 0; i < rows.length; i++) {
    const line = rows[i];
    if (isTopLevelKey(line) && line.trim() === target) {
      start = i;
      break;
    }
  }
  if (start < 0) {
    return [-1, -1];
  }
  let end = rows.length;
  for (let i = start + 1; i < rows.length; i++) {
    if (isTopLevelKey(rows[i])) {
      end = i;
      break;
    }
  }
  return [start, end];
}

function unquoteYamlScalar(raw: string): string {
  const t = raw.trim();
  if ((t.startsWith('"') && t.endsWith('"')) || (t.startsWith("'") && t.endsWith("'"))) {
    return t.substring(1, t.length - 1);
  }
  return t;
}

function parseInlineArray(inline: string): string[] {
  const trimmed = inline.trim();
  if (!trimmed.startsWith('[') || !trimmed.endsWith(']')) {
    return [];
  }
  const parts = trimmed.substring(1, trimmed.length - 1).split(',');
  const out: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    const item = unquoteYamlScalar(parts[i]);
    if (item.length > 0) {
      out.push(item);
    }
  }
  return out;
}

function readBlockList(rows: string[], start: number, end: number, subKey: string): string[] | null {
  const prefix = `${subKey}:`;
  for (let i = start + 1; i < end; i++) {
    const trimmed = rows[i].trim();
    if (!trimmed.startsWith(prefix)) {
      continue;
    }
    const indent = rows[i].length - rows[i].trimStart().length;
    const inline = trimmed.substring(prefix.length).trim();
    if (inline.length > 0) {
      return parseInlineArray(inline);
    }
    const items: string[] = [];
    let j = i + 1;
    while (j < end) {
      const sub = rows[j];
      const subTrim = sub.trim();
      if (subTrim.length === 0 || subTrim.startsWith('#')) {
        j++;
        continue;
      }
      const subIndent = sub.length - sub.trimStart().length;
      if (subIndent <= indent && !subTrim.startsWith('- ')) {
        break;
      }
      if (subTrim.startsWith('- ')) {
        const val = unquoteYamlScalar(subTrim.substring(2));
        if (val.length > 0) {
          items.push(val);
        }
      } else {
        break;
      }
      j++;
    }
    return items;
  }
  return null;
}

function readScalar(rows: string[], start: number, end: number, subKey: string): string | null {
  const prefix = `${subKey}:`;
  for (let i = start + 1; i < end; i++) {
    const trimmed = rows[i].trim();
    if (trimmed.startsWith(prefix)) {
      return unquoteYamlScalar(trimmed.substring(prefix.length));
    }
  }
  return null;
}

/** Parses comma/newline separated list input cleanly without duplicates. */
export function parseCsvOrLines(text: string): string[] {
  const parts = text.split(/[,\r\n]+/);
  const out: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    const item = parts[i].trim();
    if (item.length > 0 && out.indexOf(item) < 0) {
      out.push(item);
    }
  }
  return out;
}

export function parseDnsAdvanced(yaml: string): DnsAdvancedConfig {
  const cfg = defaultDnsAdvancedConfig();
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, 'dns');
  if (range[0] < 0) {
    return cfg;
  }
  const start = range[0];
  const end = range[1];
  const enableVal = readScalar(rows, start, end, 'enable');
  if (enableVal !== null) cfg.enable = enableVal.toLowerCase() === 'true';
  const modeVal = readScalar(rows, start, end, 'enhanced-mode');
  if (modeVal === 'fake-ip' || modeVal === 'redir-host') cfg.enhancedMode = modeVal;
  const ipv6Val = readScalar(rows, start, end, 'ipv6');
  if (ipv6Val !== null) cfg.ipv6 = ipv6Val.toLowerCase() === 'true';
  const respectVal = readScalar(rows, start, end, 'respect-rules');
  if (respectVal !== null) cfg.respectRules = respectVal.toLowerCase() === 'true';
  const rangeVal = readScalar(rows, start, end, 'fake-ip-range');
  if (rangeVal !== null && rangeVal.length > 0) cfg.fakeIpRange = rangeVal;

  const defNs = readBlockList(rows, start, end, 'default-nameserver');
  if (defNs !== null) cfg.defaultNameserver = defNs;
  const ns = readBlockList(rows, start, end, 'nameserver');
  if (ns !== null) cfg.nameserver = ns;
  const fb = readBlockList(rows, start, end, 'fallback');
  if (fb !== null) cfg.fallback = fb;
  const filter = readBlockList(rows, start, end, 'fake-ip-filter');
  if (filter !== null) cfg.fakeIpFilter = filter;
  return cfg;
}

function formatYamlItem(value: string): string {
  return /[*+:{}\[\],#&!|>'"%@`]/.test(value) ? JSON.stringify(value) : value;
}

function replaceTopLevelSection(yaml: string, key: string, newBlock: string[]): string {
  const eol = yaml.includes('\r\n') ? '\r\n' : '\n';
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, key);
  if (range[0] < 0) {
    const trimmed = yaml.replace(/\s*$/, '');
    return `${trimmed}${eol}${newBlock.join(eol)}${eol}`;
  }
  const merged = rows.slice(0, range[0]).concat(newBlock).concat(rows.slice(range[1]));
  return merged.join(eol) + (yaml.endsWith('\n') ? '' : eol);
}

export function applyDnsAdvanced(yaml: string, cfg: DnsAdvancedConfig): string {
  if (cfg.nameserver.length === 0) {
    throw new Error('主 DNS (nameserver) 不能为空');
  }
  const mode = cfg.enhancedMode === 'redir-host' ? 'redir-host' : 'fake-ip';
  const fakeIpRange = cfg.fakeIpRange.trim().length > 0 ? cfg.fakeIpRange.trim() : '198.18.0.1/16';
  const block: string[] = [
    'dns:',
    `  enable: ${cfg.enable ? 'true' : 'false'}`,
    `  ipv6: ${cfg.ipv6 ? 'true' : 'false'}`,
    `  respect-rules: ${cfg.respectRules ? 'true' : 'false'}`,
    `  enhanced-mode: ${mode}`,
    `  fake-ip-range: ${fakeIpRange}`
  ];
  if (cfg.defaultNameserver.length > 0) {
    block.push('  default-nameserver:');
    for (let i = 0; i < cfg.defaultNameserver.length; i++) {
      block.push(`    - ${formatYamlItem(cfg.defaultNameserver[i])}`);
    }
  }
  block.push('  nameserver:');
  for (let i = 0; i < cfg.nameserver.length; i++) {
    block.push(`    - ${formatYamlItem(cfg.nameserver[i])}`);
  }
  if (cfg.fallback.length > 0) {
    block.push('  fallback:');
    for (let i = 0; i < cfg.fallback.length; i++) {
      block.push(`    - ${formatYamlItem(cfg.fallback[i])}`);
    }
  }
  if (cfg.fakeIpFilter.length > 0) {
    block.push('  fake-ip-filter:');
    for (let i = 0; i < cfg.fakeIpFilter.length; i++) {
      block.push(`    - ${formatYamlItem(cfg.fakeIpFilter[i])}`);
    }
  }
  return replaceTopLevelSection(yaml, 'dns', block);
}

export function parseSnifferConfig(yaml: string): SnifferConfig {
  const cfg = defaultSnifferConfig();
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, 'sniffer');
  if (range[0] < 0) {
    cfg.enable = false;
    return cfg;
  }
  const start = range[0];
  const end = range[1];
  const enableVal = readScalar(rows, start, end, 'enable');
  if (enableVal !== null) cfg.enable = enableVal.toLowerCase() === 'true';
  const fdm = readScalar(rows, start, end, 'force-dns-mapping');
  if (fdm !== null) cfg.forceDnsMapping = fdm.toLowerCase() === 'true';
  const ppi = readScalar(rows, start, end, 'parse-pure-ip');
  if (ppi !== null) cfg.parsePureIp = ppi.toLowerCase() === 'true';
  const od = readScalar(rows, start, end, 'override-destination');
  if (od !== null) cfg.overrideDestination = od.toLowerCase() === 'true';

  let sawSniff = false;
  let hasHttp = false;
  let hasTls = false;
  let hasQuic = false;
  for (let i = start + 1; i < end; i++) {
    const t = rows[i].trim();
    if (t === 'sniff:') sawSniff = true;
    if (t === 'HTTP:') hasHttp = true;
    if (t === 'TLS:') hasTls = true;
    if (t === 'QUIC:') hasQuic = true;
  }
  if (sawSniff) {
    cfg.sniffHttp = hasHttp;
    cfg.sniffTls = hasTls;
    cfg.sniffQuic = hasQuic;
  }
  const skips = readBlockList(rows, start, end, 'skip-domain');
  if (skips !== null) cfg.skipDomains = skips;
  return cfg;
}

export function applySnifferConfig(yaml: string, cfg: SnifferConfig): string {
  const block: string[] = [
    'sniffer:',
    `  enable: ${cfg.enable ? 'true' : 'false'}`,
    `  force-dns-mapping: ${cfg.forceDnsMapping ? 'true' : 'false'}`,
    `  parse-pure-ip: ${cfg.parsePureIp ? 'true' : 'false'}`,
    `  override-destination: ${cfg.overrideDestination ? 'true' : 'false'}`,
    '  sniff:'
  ];
  if (cfg.sniffHttp) {
    block.push('    HTTP:');
    block.push('      ports: [80, 8080-8880]');
    block.push('      override-destination: true');
  }
  if (cfg.sniffTls) {
    block.push('    TLS:');
    block.push('      ports: [443, 8443]');
  }
  if (cfg.sniffQuic) {
    block.push('    QUIC:');
    block.push('      ports: [443, 8443]');
  }
  if (cfg.skipDomains.length > 0) {
    block.push('  skip-domain:');
    for (let i = 0; i < cfg.skipDomains.length; i++) {
      block.push(`    - ${formatYamlItem(cfg.skipDomains[i])}`);
    }
  }
  return replaceTopLevelSection(yaml, 'sniffer', block);
}

export interface NtpConfig {
  enable: boolean;
  server: string;
  port: number;
  interval: number;
}

export interface HostMappingRow {
  domain: string;
  value: string;
}

export interface TunnelForwardRow {
  network: string;
  address: string;
  target: string;
  proxy: string;
}

export function defaultNtpConfig(): NtpConfig {
  return {
    enable: false,
    server: 'time.apple.com',
    port: 123,
    interval: 30
  };
}

export function parseNtpConfig(yaml: string): NtpConfig {
  const cfg = defaultNtpConfig();
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, 'ntp');
  if (range[0] < 0) {
    return cfg;
  }
  const start = range[0];
  const end = range[1];
  const en = readScalar(rows, start, end, 'enable');
  if (en !== null) cfg.enable = en.toLowerCase() === 'true';
  const srv = readScalar(rows, start, end, 'server');
  if (srv !== null && srv.length > 0) cfg.server = srv;
  const portRaw = readScalar(rows, start, end, 'port');
  if (portRaw !== null) {
    const p = Number.parseInt(portRaw, 10);
    if (Number.isInteger(p) && p >= 1 && p <= 65535) cfg.port = p;
  }
  const intRaw = readScalar(rows, start, end, 'interval');
  if (intRaw !== null) {
    const iv = Number.parseInt(intRaw, 10);
    if (Number.isInteger(iv) && iv >= 1 && iv <= 1440) cfg.interval = iv;
  }
  return cfg;
}

export function applyNtpConfig(yaml: string, cfg: NtpConfig): string {
  const server = cfg.server.trim().length > 0 ? cfg.server.trim() : 'time.apple.com';
  const port = Number.isInteger(cfg.port) && cfg.port >= 1 && cfg.port <= 65535 ? cfg.port : 123;
  const interval = Number.isInteger(cfg.interval) && cfg.interval >= 1 && cfg.interval <= 1440 ? cfg.interval : 30;
  const block: string[] = [
    'ntp:',
    `  enable: ${cfg.enable ? 'true' : 'false'}`,
    '  write-to-system: false',
    `  server: ${formatYamlItem(server)}`,
    `  port: ${port}`,
    `  interval: ${interval}`
  ];
  return replaceTopLevelSection(yaml, 'ntp', block);
}

export function parseHostsSection(yaml: string): HostMappingRow[] {
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, 'hosts');
  if (range[0] < 0) {
    return [];
  }
  const out: HostMappingRow[] = [];
  for (let i = range[0] + 1; i < range[1]; i++) {
    const trimmed = rows[i].trim();
    if (trimmed.length === 0 || trimmed.startsWith('#')) {
      continue;
    }
    const colon = trimmed.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    const domain = unquoteYamlScalar(trimmed.substring(0, colon));
    const value = unquoteYamlScalar(trimmed.substring(colon + 1));
    if (domain.length > 0 && value.length > 0) {
      out.push({ domain: domain, value: value });
    }
  }
  return out;
}

export function applyHostsSection(yaml: string, entries: HostMappingRow[]): string {
  const valid: HostMappingRow[] = [];
  for (let i = 0; i < entries.length; i++) {
    const domain = entries[i].domain.trim();
    const value = entries[i].value.trim();
    if (domain.length > 0 && value.length > 0 && !/[\r\n]/.test(domain) && !/[\r\n]/.test(value)) {
      valid.push({ domain: domain, value: value });
    }
  }
  if (valid.length === 0) {
    const eol = yaml.includes('\r\n') ? '\r\n' : '\n';
    const rows = yaml.split(/\r?\n/);
    const range = findSectionRange(rows, 'hosts');
    if (range[0] < 0) {
      return yaml;
    }
    return rows.slice(0, range[0]).concat(rows.slice(range[1])).join(eol);
  }
  const block: string[] = ['hosts:'];
  for (let i = 0; i < valid.length; i++) {
    block.push(`  ${JSON.stringify(valid[i].domain)}: ${formatYamlItem(valid[i].value)}`);
  }
  return replaceTopLevelSection(yaml, 'hosts', block);
}

export function parseTunnelsSection(yaml: string): TunnelForwardRow[] {
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, 'tunnels');
  if (range[0] < 0) {
    return [];
  }
  const out: TunnelForwardRow[] = [];
  for (let i = range[0] + 1; i < range[1]; i++) {
    const trimmed = rows[i].trim();
    if (!trimmed.startsWith('- ')) {
      continue;
    }
    const item = unquoteYamlScalar(trimmed.substring(2));
    const parts = item.split(',');
    if (parts.length < 4) {
      continue;
    }
    // Format: network,address,target,proxy (network may be "tcp/udp" or "tcp" or "udp")
    const network = parts[0].trim();
    const address = parts[1].trim();
    const target = parts[2].trim();
    const proxy = parts.slice(3).join(',').trim();
    if (network.length > 0 && address.length > 0 && target.length > 0 && proxy.length > 0) {
      out.push({ network: network, address: address, target: target, proxy: proxy });
    }
  }
  return out;
}

export function applyTunnelsSection(yaml: string, entries: TunnelForwardRow[]): string {
  const valid: TunnelForwardRow[] = [];
  for (let i = 0; i < entries.length; i++) {
    const e = entries[i];
    const net = e.network.trim();
    const addr = e.address.trim();
    const tgt = e.target.trim();
    const proxy = e.proxy.trim();
    if (net.length > 0 && addr.length > 0 && tgt.length > 0 && proxy.length > 0) {
      valid.push({ network: net, address: addr, target: tgt, proxy: proxy });
    }
  }
  if (valid.length === 0) {
    const eol = yaml.includes('\r\n') ? '\r\n' : '\n';
    const rows = yaml.split(/\r?\n/);
    const range = findSectionRange(rows, 'tunnels');
    if (range[0] < 0) {
      return yaml;
    }
    return rows.slice(0, range[0]).concat(rows.slice(range[1])).join(eol);
  }
  const block: string[] = ['tunnels:'];
  for (let i = 0; i < valid.length; i++) {
    const e = valid[i];
    block.push(`  - ${JSON.stringify(`${e.network},${e.address},${e.target},${e.proxy}`)}`);
  }
  return replaceTopLevelSection(yaml, 'tunnels', block);
}

export interface ProxyAuthAccount {
  username: string;
  password: string;
}

export function parseAuthSection(yaml: string): ProxyAuthAccount[] {
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, 'authentication');
  if (range[0] < 0) {
    return [];
  }
  const out: ProxyAuthAccount[] = [];
  for (let i = range[0] + 1; i < range[1]; i++) {
    const trimmed = rows[i].trim();
    if (!trimmed.startsWith('- ')) {
      continue;
    }
    const raw = unquoteYamlScalar(trimmed.substring(2));
    const colon = raw.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    const user = raw.substring(0, colon).trim();
    const pass = raw.substring(colon + 1);
    if (user.length > 0 && pass.length > 0) {
      out.push({ username: user, password: pass });
    }
  }
  return out;
}

export function applyAuthSection(yaml: string, accounts: ProxyAuthAccount[]): string {
  const valid: ProxyAuthAccount[] = [];
  for (let i = 0; i < accounts.length; i++) {
    const u = accounts[i].username.trim();
    const p = accounts[i].password;
    if (u.length > 0 && p.length > 0 && !/[:\r\n]/.test(u) && !/[\r\n]/.test(p)) {
      valid.push({ username: u, password: p });
    }
  }
  if (valid.length === 0) {
    const eol = yaml.includes('\r\n') ? '\r\n' : '\n';
    const rows = yaml.split(/\r?\n/);
    const range = findSectionRange(rows, 'authentication');
    if (range[0] < 0) {
      return yaml;
    }
    return rows.slice(0, range[0]).concat(rows.slice(range[1])).join(eol);
  }
  const block: string[] = ['authentication:'];
  for (let i = 0; i < valid.length; i++) {
    block.push(`  - ${JSON.stringify(`${valid[i].username}:${valid[i].password}`)}`);
  }
  return replaceTopLevelSection(yaml, 'authentication', block);
}

/** Redacts controller secret and inbound authentication credentials before UI preview. */
export function redactSecretsInYaml(yaml: string): string {
  const noSecret = yaml.replace(/^(\s*secret\s*:\s*).+$/gm, '$1"<redacted>"');
  const rows = noSecret.split(/\r?\n/);
  const range = findSectionRange(rows, 'authentication');
  if (range[0] >= 0) {
    for (let i = range[0] + 1; i < range[1]; i++) {
      if (rows[i].trim().startsWith('- ')) {
        const raw = unquoteYamlScalar(rows[i].trim().substring(2));
        const colon = raw.indexOf(':');
        const user = colon > 0 ? raw.substring(0, colon) : 'user';
        rows[i] = `  - ${JSON.stringify(`${user}:<redacted>`)}`;
      }
    }
  }
  return rows.join(yaml.includes('\r\n') ? '\r\n' : '\n');
}

export const TUN_STACK_OPTIONS: string[] = ['gvisor', 'system', 'mixed'];

export interface TunSectionConfig {
  enable: boolean;
  stack: string;
  mtu: number;
  autoRoute: boolean;
  strictRoute: boolean;
  autoDetectInterface: boolean;
  disableIcmpForwarding: boolean;
  dnsHijack: string[];
  routeExcludeAddress: string[];
}

export function defaultTunSectionConfig(): TunSectionConfig {
  return {
    enable: true,
    stack: 'gvisor',
    mtu: 1500,
    autoRoute: true,
    strictRoute: false,
    autoDetectInterface: true,
    disableIcmpForwarding: false,
    dnsHijack: ['any:53', 'tcp://any:53'],
    routeExcludeAddress: []
  };
}

export function parseTunSection(yaml: string): TunSectionConfig {
  const cfg = defaultTunSectionConfig();
  const rows = yaml.split(/\r?\n/);
  const range = findSectionRange(rows, 'tun');
  if (range[0] < 0) {
    return cfg;
  }
  const en = readScalar(rows, range[0], range[1], 'enable');
  if (en !== null) cfg.enable = en.toLowerCase() === 'true';
  const stack = readScalar(rows, range[0], range[1], 'stack');
  if (stack !== null && TUN_STACK_OPTIONS.indexOf(stack.toLowerCase()) >= 0) {
    cfg.stack = stack.toLowerCase();
  }
  const mtuRaw = readScalar(rows, range[0], range[1], 'mtu');
  if (mtuRaw !== null) {
    const mtu = Number.parseInt(mtuRaw, 10);
    if (Number.isFinite(mtu)) {
      cfg.mtu = Math.max(576, Math.min(1500, mtu));
    }
  }
  const ar = readScalar(rows, range[0], range[1], 'auto-route');
  if (ar !== null) cfg.autoRoute = ar.toLowerCase() === 'true';
  const sr = readScalar(rows, range[0], range[1], 'strict-route');
  if (sr !== null) cfg.strictRoute = sr.toLowerCase() === 'true';
  const ad = readScalar(rows, range[0], range[1], 'auto-detect-interface');
  if (ad !== null) cfg.autoDetectInterface = ad.toLowerCase() === 'true';
  const icmp = readScalar(rows, range[0], range[1], 'disable-icmp-forwarding');
  if (icmp !== null) cfg.disableIcmpForwarding = icmp.toLowerCase() === 'true';
  const hijack = readBlockList(rows, range[0], range[1], 'dns-hijack');
  if (hijack !== null && hijack.length > 0) cfg.dnsHijack = hijack;
  const exclude = readBlockList(rows, range[0], range[1], 'route-exclude-address');
  if (exclude !== null) cfg.routeExcludeAddress = exclude;
  return cfg;
}

export function applyTunSection(yaml: string, cfg: TunSectionConfig): string {
  const stack = TUN_STACK_OPTIONS.indexOf(cfg.stack.trim().toLowerCase()) >= 0
    ? cfg.stack.trim().toLowerCase()
    : 'gvisor';
  const mtu = Math.max(576, Math.min(1500, Number.isFinite(cfg.mtu) ? Math.round(cfg.mtu) : 1500));
  const block: string[] = [
    'tun:',
    `  enable: ${cfg.enable ? 'true' : 'false'}`,
    `  stack: ${stack}`,
    `  mtu: ${mtu}`,
    `  auto-route: ${cfg.autoRoute ? 'true' : 'false'}`,
    `  strict-route: ${cfg.strictRoute ? 'true' : 'false'}`,
    `  auto-detect-interface: ${cfg.autoDetectInterface ? 'true' : 'false'}`,
    `  disable-icmp-forwarding: ${cfg.disableIcmpForwarding ? 'true' : 'false'}`
  ];
  const hijack = cfg.dnsHijack.length > 0 ? cfg.dnsHijack : ['any:53', 'tcp://any:53'];
  block.push('  dns-hijack:');
  for (let i = 0; i < hijack.length; i++) {
    block.push(`    - ${JSON.stringify(hijack[i])}`);
  }
  if (cfg.routeExcludeAddress.length > 0) {
    block.push('  route-exclude-address:');
    for (let i = 0; i < cfg.routeExcludeAddress.length; i++) {
      block.push(`    - ${JSON.stringify(cfg.routeExcludeAddress[i])}`);
    }
  }
  return replaceTopLevelSection(yaml, 'tun', block);
}
