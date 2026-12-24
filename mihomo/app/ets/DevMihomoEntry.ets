/**
 * Developer entry for the mihomo P0 device checks.
 *
 * Why this exists: a VpnExtensionAbility cannot be started from `hdc shell aa start`
 * (extensions are not UI abilities), and the smoke page would need a human to tap
 * buttons. The P0 device items therefore need one non-UI path that the device
 * scripts can drive:
 *
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev start
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev endpoints
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev dev-config
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev select
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev dev-config-clear
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-prefs
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-on --ps mitmHosts a.example.com
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-off --ps mitmHosts a.example.com
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-state --ps mitmHost a.example.com
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-export --ps mitmHost a.example.com
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-clean --ps mitmKeep 20
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-probe --ps mitmUrl https://a.example.com/
 *   hdc shell aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev mitm-ca
 *
 * The `mitm-*` modes drive the MITM device acceptance (96-mitm-device.ps1):
 * they persist the capture preferences, report what the capture directory
 * holds, export the newest decrypted record and clean its body files - all on
 * the files the VPN extension's proxy writes, because the UI process cannot see
 * that proxy's memory - and issue one https request from the app. The VPN tunnel
 * excludes this app's own package (`blockedApplications`), so that request is an
 * app-connectivity probe, not a kernel -> proxy hop; the device script proves the
 * hop with a third-party app (the system browser) instead.
 *
 * Everything this file does is gated on `BuildProfile.DEBUG`, so a release HAP
 * compiled from the same sources answers no mode at all: the whole capability is
 * absent from the shipped package instead of being hidden behind a flag.
 *
 * The controller secret is printed to hilog on purpose. It is a per-install
 * random value, the controller listens on 127.0.0.1 only, and the device scripts
 * have no other way to read app-private preferences from `hdc shell`.
 */
import { UIAbility, Want } from '@kit.AbilityKit';
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import BuildProfile from 'BuildProfile';
import { MihomoApi } from './data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from './core/MihomoController';
import { requestMihomo } from './core/MihomoSession';
import { MITM_CA_SUBDIR, MitmRecord, exportRecord } from './data/MitmApi';
import { MITM_RECORD_LIMIT, captureDir, cleanBodiesOnDisk, isDecryptedRecord, loadRecordsFromDisk, matchRecords } from './data/MitmRecords';
import { loadMitmPrefs, parseHosts, saveMitmPrefs } from './data/MitmRoutes';
import { caCertPath } from './data/MitmCertState';
import { probeHttps } from './DevMitmProbe';

const TAG: string = 'mihomo-dev';
const VERSION_WAIT_MS: number = 30000;
const VERSION_POLL_MS: number = 500;
// Must match DEBUG_FAULT_FILE in vpn/MihomoVpnAbility.ets: the supervisor in the
// VPN extension process consumes it, because this process cannot stop that kernel.
const DEV_FAULT_FILE: string = 'mihomo/dev-kernel-fault';
// The config loader (core/RawConfig) prefers this file over the packaged default
// once it exists, so this is how a device run swaps in a selectable group without
// touching the P0-verified template.
const DEV_CONFIG_FILE: string = 'mihomo/config.min.yaml';
const DEV_SELECT_GROUP: string = 'PROXY';
const DEV_SELECT_TARGET: string = 'node-b';
// Two unreachable socks5 nodes: the policy test selects between them but never
// sends traffic, and MATCH,DIRECT keeps the rest of the routing untouched.
const DEV_CONFIG_TEMPLATE: string = `mixed-port: 7890
allow-lan: false
bind-address: 127.0.0.1
mode: rule
log-level: info
ipv6: false
profile:
  store-selected: true
external-controller: 127.0.0.1:${CONTROLLER_ENDPOINT_PORT}
secret: "__SECRET__"
tun:
  enable: true
  stack: gvisor
  mtu: 1400
  file-descriptor: __TUN_FD__
  auto-route: false
  auto-detect-interface: false
  dns-hijack:
    - "any:53"
dns:
  enable: true
  ipv6: false
  listen: 127.0.0.1:1053
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  nameserver:
    - 223.5.5.5
proxies:
  - name: node-a
    type: socks5
    server: 127.0.0.1
    port: 9
  - name: node-b
    type: socks5
    server: 127.0.0.1
    port: 9
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - node-a
      - node-b
rules:
  - MATCH,DIRECT
`;

function log(message: string): void {
  console.info(`${TAG} ${message}`);
}

function logError(message: string): void {
  console.error(`${TAG} ${message}`);
}

function describe(error: Object): string {
  if (error instanceof Error) {
    return error.message;
  }
  return JSON.stringify(error);
}

/** Resolves once the controller answers an authenticated /version, or null on timeout. */
async function waitForVersion(api: MihomoApi): Promise<string | null> {
  const deadline: number = Date.now() + VERSION_WAIT_MS;
  while (Date.now() < deadline) {
    const version = await api.getVersion();
    if (version.ok && version.data !== undefined) {
      return `${version.data.version} meta=${version.data.meta}`;
    }
    await new Promise<void>((resolve: () => void): void => {
      setTimeout(resolve, VERSION_POLL_MS);
    });
  }
  return null;
}

async function runStart(ability: UIAbility, api: MihomoApi): Promise<void> {
  const startedAt: number = Date.now();
  try {
    await requestMihomo(ability.context, true);
  } catch (error) {
    logError(`start rejected: ${describe(error as Object)}`);
    return;
  }
  log('extension start accepted');
  const version: string | null = await waitForVersion(api);
  if (version === null) {
    logError(`version timeout after ${VERSION_WAIT_MS} ms`);
    return;
  }
  log(`version ${version} ready in ${Date.now() - startedAt} ms`);
}

async function runStop(ability: UIAbility): Promise<void> {
  try {
    await requestMihomo(ability.context, false);
    log('extension stop accepted');
  } catch (error) {
    logError(`stop rejected: ${describe(error as Object)}`);
  }
}

async function runEndpoints(api: MihomoApi): Promise<void> {
  const version = await api.getVersion();
  if (version.ok && version.data !== undefined) {
    log(`GET /version 200 ${JSON.stringify(version.data)}`);
  } else {
    logError(`GET /version failed status=${version.status} error=${version.error}`);
  }

  const configs = await api.getConfigs();
  if (configs.ok && configs.data !== undefined) {
    log(`GET /configs 200 ${JSON.stringify(configs.data)}`);
  } else {
    logError(`GET /configs failed status=${configs.status} error=${configs.error}`);
  }

  const proxies = await api.getProxies();
  if (proxies.ok && proxies.data !== undefined) {
    log(`GET /proxies 200 ${JSON.stringify(proxies.data)}`);
  } else {
    logError(`GET /proxies failed status=${proxies.status} error=${proxies.error}`);
  }
}

/**
 * The extension and the UI ability resolve `filesDir` differently on this device
 * (recorded in docs/P1-STARTUP-RECOVERY-20261216.md), and the kernel home is built
 * from whichever context the extension passes to kernelInit. Rather than assuming
 * one, the dev config is written to both roots; the device check proves the kernel
 * actually loaded it, and hilog names every path it wrote.
 */
function devConfigPaths(ability: UIAbility): string[] {
  const paths: string[] = [`${ability.context.filesDir}/${DEV_CONFIG_FILE}`];
  try {
    const applicationDir: string = ability.context.getApplicationContext().filesDir;
    const candidate: string = `${applicationDir}/${DEV_CONFIG_FILE}`;
    if (applicationDir.length > 0 && candidate !== paths[0]) {
      paths.push(candidate);
    }
  } catch (error) {
    logError(`dev-config application context unavailable: ${describe(error as Object)}`);
  }
  return paths;
}

/**
 * Writes the two-node config the policy test needs to <filesDir>/mihomo/config.min.yaml.
 * The directory already exists after the first kernel start; running this before
 * any start fails loudly instead of creating app-private directories from here.
 */
async function runDevConfigWrite(ability: UIAbility): Promise<void> {
  const written: string[] = [];
  for (const path of devConfigPaths(ability)) {
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, DEV_CONFIG_TEMPLATE);
      fs.closeSync(file);
      written.push(path);
    } catch (error) {
      logError(`dev-config write failed path=${path}: ${describe(error as Object)}`);
    }
  }
  if (written.length === 0) {
    logError('dev-config written none (no writable kernel home)');
    return;
  }
  log(`dev-config written=${written.join(',')} nodes=node-a,node-b store-selected=true ok=true`);
}

async function runDevConfigClear(ability: UIAbility): Promise<void> {
  const cleared: string[] = [];
  for (const path of devConfigPaths(ability)) {
    try {
      fs.unlinkSync(path);
      cleared.push(path);
    } catch (error) {
      logError(`dev-config clear failed path=${path}: ${describe(error as Object)}`);
    }
  }
  log(`dev-config cleared=${cleared.join(',')} count=${cleared.length}`);
}

/**
 * Selects DEV_SELECT_TARGET in DEV_SELECT_GROUP and reports the group's `now`
 * afterwards, so the device script can prove the kernel accepted the write before
 * it restarts the kernel and checks that the choice survived.
 */
async function runSelect(api: MihomoApi, target: string): Promise<void> {
  const selected = await api.selectProxy(DEV_SELECT_GROUP, target);
  if (!selected.ok) {
    logError(`select group=${DEV_SELECT_GROUP} target=${target} failed status=${selected.status} error=${selected.error}`);
    return;
  }
  const proxy = await api.getProxy(DEV_SELECT_GROUP);
  let now: string = '';
  const node = proxy.data;
  if (proxy.ok && node !== undefined && node.now !== undefined) {
    now = node.now;
  }
  log(`select group=${DEV_SELECT_GROUP} target=${target} now=${now} ok=${now === target}`);
}

function hostsText(hosts: string[]): string {
  return hosts.length === 0 ? 'none' : hosts.join(',');
}

// The device scripts tag every `mitm-*` command with a nonce and look for it in
// hilog: an identical answer from an earlier run must not be mistaken for this
// one. Empty when the caller supplied none.
let mitmNonce: string = '';

function logMitm(message: string): void {
  log(`${message} nonce=${mitmNonce}`);
}

/** Logs the persisted capture preferences: `mitm-prefs enabled=… hosts=… scripts=…`. */
async function runMitmPrefs(ability: UIAbility): Promise<void> {
  const prefs = await loadMitmPrefs(ability.context);
  logMitm(`mitm-prefs enabled=${prefs.enabled} hosts=${hostsText(prefs.hosts)} scripts=${prefs.scriptsEnabled}`);
}

/**
 * Persists the capture switch. Capture now covers every host, so the legacy
 * host list is optional: whatever `mitmHosts` carries is stored for the prefs
 * line and record filtering, an empty value is accepted. The VPN extension
 * reads the switch when it starts, so the caller restarts the tunnel afterwards.
 * Disabling keeps the hosts it was given, so an acceptance run can restore what
 * it found.
 */
async function runMitmOn(ability: UIAbility, enabled: boolean, rawHosts: string): Promise<void> {
  const hosts: string[] = parseHosts(rawHosts);
  await saveMitmPrefs(ability.context, enabled, hosts);
  await runMitmPrefs(ability);
}

function fileExists(path: string): boolean {
  if (path.length === 0) {
    return false;
  }
  try {
    return fs.accessSync(path);
  } catch (error) {
    return false;
  }
}

/** `true` when the record carries an Authorization header and it is masked. */
function authorizationMasked(record: MitmRecord): string {
  const values: Array<string> | undefined = record.reqHeaders['Authorization'];
  if (values === undefined || values.length === 0) {
    return 'none';
  }
  return values[0] === '***' ? 'true' : 'false';
}

/**
 * Reports what the capture directory holds, then the newest decrypted record
 * (for `mitmHost` when given). The UI process reads the same documents the page
 * lists, so this is the page's view of the extension's captures.
 */
async function runMitmState(ability: UIAbility, host: string): Promise<void> {
  const filesDir: string = ability.context.filesDir;
  const dir: string = captureDir(filesDir);
  const records: MitmRecord[] = loadRecordsFromDisk(filesDir, MITM_RECORD_LIMIT);
  let decrypted: number = 0;
  let refused: number = 0;
  let bodies: number = 0;
  try {
    const names: string[] = fs.listFileSync(dir);
    for (let i = 0; i < names.length; i++) {
      if (names[i].endsWith('.req') || names[i].endsWith('.resp')) {
        bodies++;
      }
    }
  } catch (error) {
    // no capture directory yet: nothing has been captured
  }
  for (let i = 0; i < records.length; i++) {
    if (records[i].tunneled) {
      continue;
    }
    if (isDecryptedRecord(records[i])) {
      decrypted++;
    } else {
      refused++;
    }
  }
  logMitm(`mitm-state dir=${dir} records=${records.length} decrypted=${decrypted} refused=${refused} bodies=${bodies}` +
    ` caExists=${fileExists(caCertPath(`${filesDir}/mihomo/${MITM_CA_SUBDIR}`))}`);
  const newest: MitmRecord | null = newestRecord(records, host, true);
  if (newest === null) {
    logMitm(`mitm-record none host=${host.length === 0 ? 'any' : host}`);
    return;
  }
  const record: MitmRecord = newest;
  logMitm(`mitm-record id=${record.id} host=${record.host} method=${record.method} status=${record.status}` +
    ` startedAt=${record.startedAt} durationMs=${record.durationMs} tunneled=${record.tunneled}` +
    ` authMasked=${authorizationMasked(record)} reqBody=${fileExists(record.reqBodyFile === undefined ? '' : record.reqBodyFile)}` +
    ` respBody=${fileExists(record.respBodyFile === undefined ? '' : record.respBodyFile)}` +
    ` reqBytes=${record.reqBytes} respBytes=${record.respBytes} error=${record.error === undefined ? '' : record.error}`);
}

/**
 * The newest non-tunnelled record overall, or for `host` when one is given.
 * A refused handshake (record with an error) only counts when `includeRefused`
 * is set: it is the newest event for the state line, but there is nothing to
 * export from it.
 */
function newestRecord(records: MitmRecord[], host: string, includeRefused: boolean): MitmRecord | null {
  const candidates: MitmRecord[] = host.length === 0 ? records : matchRecords(records, host);
  let newest: MitmRecord | null = null;
  for (let i = 0; i < candidates.length; i++) {
    if (candidates[i].tunneled || (!includeRefused && !isDecryptedRecord(candidates[i]))) {
      continue;
    }
    if (newest === null || candidates[i].startedAt > newest.startedAt) {
      newest = candidates[i];
    }
  }
  return newest;
}

/** Logs base64 chunks of a text so a device script can pull a sandbox file safely. */
function logBase64Chunks(prefix: string, text: string): number {
  const bytes: Uint8Array = new util.TextEncoder().encodeInto(text);
  const encoded: string = new util.Base64Helper().encodeToStringSync(bytes);
  const chunk: number = 200;
  const parts: number = Math.ceil(encoded.length / chunk);
  for (let i = 0; i < parts; i++) {
    logMitm(`${prefix}-part=${i} data=${encoded.substring(i * chunk, (i + 1) * chunk)}`);
  }
  return parts;
}

/** Exports the newest decrypted record for `mitmHost` the way the page's button does. */
async function runMitmExport(ability: UIAbility, host: string): Promise<void> {
  const records: MitmRecord[] = loadRecordsFromDisk(ability.context.filesDir, MITM_RECORD_LIMIT);
  const found: MitmRecord | null = newestRecord(records, host, false);
  if (found === null) {
    logMitm(`mitm-export ok=false path= bytes=0 parts=0 error=no decrypted record for host ${host.length === 0 ? 'any' : host}`);
    return;
  }
  const exported = exportRecord(ability.context.filesDir, found);
  let parts: number = 0;
  let exportError: string = exported.error;
  if (exported.ok) {
    try {
      const text: string = fs.readTextSync(exported.path);
      parts = logBase64Chunks('mitm-export', text);
    } catch (error) {
      exportError = `read exported document failed: ${error instanceof Error ? error.message : String(error)}`;
    }
  }
  logMitm(`mitm-export ok=${exported.ok} path=${exported.path} bytes=${exported.bytes} parts=${parts} error=${exportError}`);
}

async function runMitmClean(ability: UIAbility, keep: number): Promise<void> {
  const removed: number = cleanBodiesOnDisk(ability.context.filesDir, keep);
  logMitm(`mitm-clean removed=${removed} keep=${keep}`);
}

/**
 * Reports the CA certificate the proxy wrote as chunked base64. `hdc shell`
 * cannot read the 0700 ca directory, while this debug entry runs inside the app
 * sandbox; only ca.crt is read (never ca.key) and the body contains no spaces,
 * so each hilog line stays intact. Format:
 *   mitm-ca-part=<i> data=<base64 chunk>
 *   mitm-ca done=true parts=<n> exists=<true|false> bytes=<base64 length>
 */
async function runMitmCa(ability: UIAbility): Promise<void> {
  const path: string = caCertPath(`${ability.context.filesDir}/mihomo/${MITM_CA_SUBDIR}`);
  let pem: string = '';
  try {
    if (fileExists(path)) {
      pem = fs.readTextSync(path);
    }
  } catch (error) {
    pem = '';
  }
  const begin: string = '-----BEGIN CERTIFICATE-----';
  const finish: string = '-----END CERTIFICATE-----';
  const from: number = pem.indexOf(begin);
  const to: number = pem.indexOf(finish);
  let body: string = '';
  if (from >= 0 && to > from) {
    const raw: string = pem.substring(from + begin.length, to);
    for (let i = 0; i < raw.length; i++) {
      const ch: string = raw.charAt(i);
      if (ch !== ' ' && ch !== '\t' && ch !== '\r' && ch !== '\n') {
        body += ch;
      }
    }
  }
  if (body.length === 0) {
    logMitm('mitm-ca done=true parts=0 exists=false bytes=0');
    return;
  }
  const chunk: number = 200;
  const parts: number = Math.ceil(body.length / chunk);
  for (let i = 0; i < parts; i++) {
    logMitm(`mitm-ca-part=${i} data=${body.substring(i * chunk, (i + 1) * chunk)}`);
  }
  logMitm(`mitm-ca done=true parts=${parts} exists=true bytes=${body.length}`);
}

/** One https GET from the app process (app connectivity; VPN excludes this package). */
async function runMitmProbe(rawUrl: string): Promise<void> {
  const probed = await probeHttps(rawUrl);
  logMitm(`mitm-probe url=${probed.url} status=${probed.status} ms=${probed.ms} bytes=${probed.bytes} error=${probed.error}`);
}

function wantText(want: Want, key: string): string {
  const parameters: Record<string, Object> | undefined = want.parameters;
  if (parameters === undefined) {
    return '';
  }
  const value: Object | undefined = parameters[key];
  return typeof value === 'string' ? value as string : '';
}

function wantNumber(want: Want, key: string, fallback: number): number {
  const parsed: number = Number(wantText(want, key));
  return Number.isInteger(parsed) && parsed >= 0 ? parsed : fallback;
}

async function run(ability: UIAbility, mode: string, want: Want): Promise<void> {
  mitmNonce = wantText(want, 'mitmNonce');
  const secret: string = await loadControllerSecret(ability.context);
  // Printed before any request so a failed start still leaves the secret behind.
  log(`secret=${secret} port=${CONTROLLER_ENDPOINT_PORT}`);
  const api: MihomoApi = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
  if (mode === 'start') {
    await runStart(ability, api);
    return;
  }
  if (mode === 'stop') {
    await runStop(ability);
    return;
  }
  if (mode === 'endpoints') {
    await runEndpoints(api);
    return;
  }
  if (mode === 'fault-stop') {
    // The kernel lives in the VPN extension process, so arming the file the
    // supervisor polls is the only way to fault the kernel it actually watches.
    const path: string = `${ability.context.filesDir}/${DEV_FAULT_FILE}`;
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.closeSync(file);
      log(`fault-stop armed=${path} ok=true`);
    } catch (error) {
      logError(`fault-stop arm failed: ${describe(error as Object)}`);
    }
    return;
  }
  if (mode === 'dev-config') {
    await runDevConfigWrite(ability);
    return;
  }
  if (mode === 'dev-config-clear') {
    await runDevConfigClear(ability);
    return;
  }
  if (mode === 'mitm-prefs') {
    await runMitmPrefs(ability);
    return;
  }
  if (mode === 'mitm-on') {
    await runMitmOn(ability, true, wantText(want, 'mitmHosts'));
    return;
  }
  if (mode === 'mitm-off') {
    await runMitmOn(ability, false, wantText(want, 'mitmHosts'));
    return;
  }
  if (mode === 'mitm-state') {
    await runMitmState(ability, wantText(want, 'mitmHost'));
    return;
  }
  if (mode === 'mitm-export') {
    await runMitmExport(ability, wantText(want, 'mitmHost'));
    return;
  }
  if (mode === 'mitm-clean') {
    await runMitmClean(ability, wantNumber(want, 'mitmKeep', 20));
    return;
  }
  if (mode === 'mitm-ca') {
    await runMitmCa(ability);
    return;
  }
  if (mode === 'mitm-probe') {
    await runMitmProbe(wantText(want, 'mitmUrl'));
    return;
  }
  if (mode === 'select') {
    const parameters: Record<string, Object> | undefined = want.parameters;
    const requested: Object | undefined = parameters === undefined ? undefined : parameters['target'];
    const target: string = typeof requested === 'string' ? requested as string : DEV_SELECT_TARGET;
    await runSelect(api, target);
    return;
  }
  logError(`unknown mode ${mode}`);
}

/**
 * Fire-and-forget hook for `EntryAbility.onCreate`. Returns immediately; the work
 * continues on the ability's ability context, which outlives this call.
 */
export function handleMihomoDevWant(ability: UIAbility, want: Want): void {
  if (!BuildProfile.DEBUG) {
    return;
  }
  const parameters: Record<string, Object> | undefined = want.parameters;
  if (parameters === undefined) {
    return;
  }
  const requested: Object | undefined = parameters['mihomoDev'];
  if (typeof requested !== 'string') {
    return;
  }
  run(ability, requested as string, want).catch((error: Object): void => {
    logError(`unhandled: ${describe(error)}`);
  });
}
