import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { socket, vpnExtension } from '@kit.NetworkKit';
import { IP4Header, IPPacketFactory, PacketUtil, TCPPacketFactory, TCPHeader, UDPPacketFactory, ICMPPacketFactory, VpnByteReader } from './VpnPacket';
import { VpnProtocol, VpnSession } from './VpnSession';
import { VpnStateStore } from './VpnState';
import { VpnHost } from './VpnHost';

const LOG_DOMAIN: number = 0x0701;
const LOG_TAG: string = 'VpnTunnel';

/** API 22+ capability; invocation is feature-detected before touching the method. */
interface ProcessProtectedVpnConnection {
  protectProcessNet?: () => Promise<void>;
}

export class VpnTunnelParams {
  startToken: number = 0;
  proxyHost: string = '127.0.0.1';
  proxyPort: number = 9099;
  allowApps: string[] = [];
  disallowApps: string[] = [];
  proxyPassDomains: string[] = [];
  ownBundleName: string = 'com.aquascope.app';
}

export class VpnTunnel {
  private static readonly MAX_PACKET_LEN: number = 32767;
  private static readonly MAX_SESSIONS: number = 512;
  private static readonly CREATE_ATTEMPTS: number = 3;
  // Delay before attempt 2 and 3. The system needs a moment to release the
  // previous tunnel; retrying immediately reproduces 2200003.
  private static readonly CREATE_RETRY_DELAYS: number[] = [0, 400, 1200];
  private static readonly EAGAIN_FIRST_DELAY_MS: number = 5;
  private static readonly EAGAIN_MAX_DELAY_MS: number = 120;
  private static readonly HTTP_METHODS: string[] = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE',
    'HEAD', 'OPTIONS', 'TRACE', 'CONNECT', 'PROPFIND', 'REPORT', 'PRI'];

  private readonly context: common.VpnExtensionContext;
  private readonly params: VpnTunnelParams;
  private tunFd: number = -1;
  private running: boolean = false;
  private stopped: boolean = false;
  private readonly sessions: Map<string, VpnSession> = new Map();
  private readonly udpFlushing: Set<string> = new Set();
  private tunWriteChain: Promise<void> = Promise.resolve();
  private v6PacketCount: number = 0;
  private quicBlockCount: number = 0;
  private tlsSynCount: number = 0;

  constructor(context: common.VpnExtensionContext, params: VpnTunnelParams) {
    this.context = context;
    this.params = params;
  }

  async start(): Promise<void> {
    if (this.stopped) {
      return;
    }
    try {
      const config: vpnExtension.VpnConfig = this.buildVpnConfig();
      await VpnTunnel.safeDestroy(this.context);
      if (this.stopped) {
        return;
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'pre-create vpn cleanup finished');
      this.tunFd = await this.createTunnel(config);
      // stop() can run while create() is pending. Release the late-created
      // tunnel instead of reviving capture after the user has stopped it.
      if (this.stopped) {
        this.tunFd = -1;
        await VpnTunnel.safeDestroy(this.context);
        return;
      }
      if (!VpnStateStore.started(this.params.startToken)) {
        this.stop();
        return;
      }
      this.running = true;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'vpn started, tun fd: %{public}d', this.tunFd);
      this.readLoop();
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'vpn start failed: %{public}d %{public}s', err.code, err.message ?? '');
      VpnStateStore.stopped(this.params.startToken, err.message ?? 'Could not create the VPN tunnel');
    }
  }

  // A VpnConnection that has been destroyed cannot create again: reusing the
  // handle makes the retry fail within milliseconds with 2200003. Every attempt
  // therefore gets a fresh handle and its own cleanup/backoff.
  private async createTunnel(config: vpnExtension.VpnConfig): Promise<number> {
    let lastCode: number = 0;
    let lastMessage: string = '';
    for (let attempt = 0; attempt < VpnTunnel.CREATE_ATTEMPTS; attempt++) {
      if (attempt > 0) {
        const schedule: number[] = VpnTunnel.CREATE_RETRY_DELAYS;
        const wait: number = schedule[Math.min(attempt, schedule.length - 1)];
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'vpn create attempt %{public}d after %{public}d ms',
          attempt + 1, wait);
        await VpnTunnel.delay(wait);
        if (this.stopped) {
          return -1;
        }
        await VpnTunnel.safeDestroy(this.context);
        if (this.stopped) {
          return -1;
        }
      }
      const conn: vpnExtension.VpnConnection = vpnExtension.createVpnConnection(this.context);
      try {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'calling vpn create (attempt %{public}d)', attempt + 1);
        const fd: number = await conn.create(config);
        await VpnTunnel.excludeOwnTraffic(conn);
        return fd;
      } catch (e) {
        const err = e as BusinessError;
        if (this.stopped) {
          return -1;
        }
        if (err.code !== 2203002 && err.code !== 2200003) {
          throw new Error(`vpn create failed: ${err.code} ${err.message}`);
        }
        lastCode = err.code;
        lastMessage = err.message ?? '';
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'vpn create failed %{public}d on attempt %{public}d',
          err.code, attempt + 1);
      }
    }
    throw new Error(`vpn create failed: ${lastCode} ${lastMessage}`);
  }

  // The extension's own relay sockets must stay on the physical network. If
  // they enter the tunnel this process just created, DNS and UDP relays loop
  // back into themselves and every hostname lookup fails.
  private static async excludeOwnTraffic(conn: vpnExtension.VpnConnection): Promise<void> {
    const protectedConnection: ProcessProtectedVpnConnection = conn as ProcessProtectedVpnConnection;
    if (typeof protectedConnection.protectProcessNet !== 'function') {
      return;
    }
    try {
      await protectedConnection.protectProcessNet();
      hilog.info(LOG_DOMAIN, LOG_TAG, 'own traffic excluded from the tunnel');
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'protectProcessNet failed: %{public}d %{public}s',
        err.code, err.message ?? '');
    }
  }

  private static async safeDestroy(context: common.VpnExtensionContext): Promise<void> {
    try {
      const conn: vpnExtension.VpnConnection = vpnExtension.createVpnConnection(context);
      const destroying: Promise<void> = conn.destroy();
      await Promise.race([destroying, VpnTunnel.delay(3000)]);
    } catch (e) {
      // 无残留 VPN 时 destroy 会拒绝，忽略即可
    }
  }

  private static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  stop(error: string = ''): void {
    this.stopped = true;
    this.running = false;
    VpnStateStore.stopped(this.params.startToken, error);
    const keys: string[] = [];
    this.sessions.forEach((value: VpnSession, key: string) => {
      keys.push(key);
    });
    for (const key of keys) {
      const session: VpnSession | undefined = this.sessions.get(key);
      if (session !== undefined) {
        this.closeSession(session);
      }
    }
    if (this.tunFd >= 0) {
      this.tunFd = -1;
      VpnTunnel.safeDestroy(this.context);
    }
  }

  /** Exposed to focused platform tests; production start still owns tunnel creation. */
  buildVpnConfigForTest(): vpnExtension.VpnConfig {
    return this.buildVpnConfig();
  }

  private buildVpnConfig(): vpnExtension.VpnConfig {
    const config: vpnExtension.VpnConfig = {
      addresses: [{
        address: {
          address: '10.0.0.2',
          family: 1
        },
        prefixLength: 32
      }, {
        address: {
          address: 'fd00::2',
          family: 2
        },
        prefixLength: 128
      }],
      routes: [{
        interface: 'vpn-tun',
        destination: {
          address: {
            address: '0.0.0.0',
            family: 1
          },
          prefixLength: 0
        },
        gateway: {
          address: '0.0.0.0',
          family: 1
        },
        hasGateway: false,
        isDefaultRoute: true
      }, {
        interface: 'vpn-tun',
        destination: {
          address: {
            address: '::',
            family: 2
          },
          prefixLength: 0
        },
        gateway: {
          address: '::',
          family: 2
        },
        hasGateway: false,
        isDefaultRoute: true
      }],
      dnsAddresses: ['223.5.5.5', '114.114.114.114'],
      mtu: 1500,
      isBlocking: true
    };
    if (this.params.allowApps.length > 0) {
      const trusted: string[] = [];
      for (const app of this.params.allowApps) {
        if (app !== this.params.ownBundleName) {
          trusted.push(app);
        }
      }
      if (trusted.length === 0) {
        throw new Error('The VPN whitelist must include an application other than Aquascope');
      }
      config.trustedApplications = trusted;
    } else {
      const blocked: string[] = [this.params.ownBundleName];
      for (const app of this.params.disallowApps) {
        if (app !== this.params.ownBundleName) {
          blocked.push(app);
        }
      }
      config.blockedApplications = blocked;
    }
    return config;
  }

  // Some device kernels expose a non-blocking descriptor even with isBlocking
  // enabled, so an idle tunnel keeps returning EAGAIN. Polling every 10 ms
  // wakes the process ~100 times a second and floods the system log; back off
  // geometrically instead and reset as soon as a packet arrives.
  private static eagainDelayMs(consecutive: number): number {
    if (consecutive <= 1) {
      return VpnTunnel.EAGAIN_FIRST_DELAY_MS;
    }
    const exponent: number = Math.min(consecutive - 1, 6);
    return Math.min(VpnTunnel.EAGAIN_FIRST_DELAY_MS * Math.pow(2, exponent),
      VpnTunnel.EAGAIN_MAX_DELAY_MS);
  }

  private async readLoop(): Promise<void> {
    const buffer: ArrayBuffer = new ArrayBuffer(VpnTunnel.MAX_PACKET_LEN);
    let error: string = '';
    let eagain: number = 0;
    while (this.running) {
      try {
        const n: number = await fs.read(this.tunFd, buffer);
        eagain = 0;
        if (!this.running || n <= 0) {
          break;
        }
        if (n > 0) {
          this.handlePacket(new Uint8Array(buffer, 0, n));
        }
      } catch (e) {
        const err = e as BusinessError;
        if (err.code === 13900010) {
          // EAGAIN means no packet is ready yet.
          eagain += 1;
          await VpnTunnel.delay(VpnTunnel.eagainDelayMs(eagain));
          continue;
        }
        hilog.error(LOG_DOMAIN, LOG_TAG, 'tun read failed: %{public}d %{public}s', err.code, err.message ?? '');
        error = err.message ?? 'VPN read failed';
        this.running = false;
      }
    }
    this.stop(error);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'tun read loop exited');
  }

  private writeToTun(data: Uint8Array): void {
    const buffer: ArrayBuffer = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
    this.tunWriteChain = this.tunWriteChain.then(async (): Promise<void> => {
      if (!this.running || this.tunFd < 0) {
        return;
      }
      await fs.write(this.tunFd, buffer);
    }).catch((e: BusinessError) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'tun write failed: %{public}s', e.message ?? '');
    });
  }

  private handlePacket(data: Uint8Array): void {
    if (data.length > 0 && (data[0] >>> 4) === 6) {
      // IPv6 默认路由已被本 VPN 接管但不做转发；回送 ICMPv6 不可达
      // 促使应用回退到可捕获的 IPv4 通道。畸形扩展头只计数并丢弃，
      // 不生成 ICMP 应答；分片不重组，也不会进入 TCP/UDP 解析。
      if (ICMPPacketFactory.v6ChainStatus(data) !== 0 ||
          ICMPPacketFactory.isV6Fragment(data)) {
        this.v6PacketCount += 1;
        return;
      }
      this.v6PacketCount += 1;
      if (this.v6PacketCount <= 3 || this.v6PacketCount % 100 === 0) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'ipv6 packet intercepted #%{public}d len %{public}d',
          this.v6PacketCount, data.length);
      }
      const unreachable: Uint8Array | null = ICMPPacketFactory.createV6Unreachable(data);
      if (unreachable !== null) {
        this.writeToTun(unreachable);
      }
      return;
    }
    const reader: VpnByteReader = new VpnByteReader(data);
    const ipHeader: IP4Header | null = IPPacketFactory.createIP4Header(reader);
    if (ipHeader === null) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'malformed IP packet');
      return;
    }
    // Reassembly is not implemented. Never interpret fragment payload as a
    // complete TCP/UDP header, which could corrupt an unrelated session.
    if (ipHeader.lastFragment || ipHeader.fragmentOffset !== 0) return;
    if (ipHeader.protocol === 6) {
      this.handleTcpPacket(ipHeader, reader);
    } else if (ipHeader.protocol === 17) {
      this.handleUdpPacket(ipHeader, reader);
    } else if (ipHeader.protocol === 1) {
      hilog.debug(LOG_DOMAIN, LOG_TAG, 'icmp packet dropped');
    } else {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'unsupported IP protocol: %{public}d', ipHeader.protocol);
    }
  }

  private handleTcpPacket(ipHeader: IP4Header, reader: VpnByteReader): void {
    const tcpHeader: TCPHeader | null = TCPPacketFactory.createTCPHeader(reader);
    if (tcpHeader === null) {
      return;
    }
    if (tcpHeader.isSYN() && tcpHeader.destinationPort === 443) {
      this.tlsSynCount += 1;
      if (this.tlsSynCount <= 5 || this.tlsSynCount % 50 === 0) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'tcp syn :443 #%{public}d dst %{public}s',
          this.tlsSynCount, PacketUtil.intToIPAddress(ipHeader.destinationIP));
      }
    }
    const dataLength: number = reader.remaining();
    const destinationIP: number = ipHeader.destinationIP;
    const sourceIP: number = ipHeader.sourceIP;
    const sourcePort: number = tcpHeader.sourcePort;
    const destinationPort: number = tcpHeader.destinationPort;
    if (tcpHeader.isSYN()) {
      this.replySynAck(ipHeader, tcpHeader);
    } else if (tcpHeader.isACK()) {
      const key: string = VpnSession.connectionKey(VpnProtocol.TCP, destinationIP, destinationPort,
        sourceIP, sourcePort);
      const session: VpnSession | undefined = this.sessions.get(key);
      if (session === undefined) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'ack for unknown session: %{public}s', key);
        if (tcpHeader.isFIN()) {
          this.sendLastAck(ipHeader, tcpHeader);
        } else if (!tcpHeader.isRST()) {
          this.sendRstPacket(ipHeader, tcpHeader, dataLength);
        }
        return;
      }
      session.lastIpHeader = ipHeader;
      session.lastTcpHeader = tcpHeader;
      if (dataLength > 0) {
        const payload: Uint8Array = reader.readBytes(dataLength);
        // Only acknowledge bytes contiguous with the receive cursor. Gaps
        // and duplicates must not enter the upstream stream or advance ACK.
        if (tcpHeader.sequenceNumber === session.recSequence) {
          const addedLength: number = session.addSendingData(payload.slice());
          this.initProxyConnect(session);
          this.sendAck(ipHeader, tcpHeader, addedLength, session);
          // PSH is a delivery hint, not a message boundary. ACK-only segments
          // can contain request data and must be forwarded immediately too.
          this.pushDataToDestination(session, tcpHeader);
        } else {
          this.sendAckForDisorder(ipHeader, tcpHeader, session.recSequence);
        }
      } else {
        this.acceptAck(tcpHeader, session);
        if (session.isClosingConnection) {
          this.sendFinAck(ipHeader, tcpHeader, session);
        } else if (session.isAckedToFin && !tcpHeader.isFIN()) {
          this.closeSession(session);
        }
      }
      if (tcpHeader.isPSH()) {
        this.pushDataToDestination(session, tcpHeader);
      } else if (tcpHeader.isFIN()) {
        this.ackFinAck(ipHeader, tcpHeader, session);
      } else if (tcpHeader.isRST()) {
        session.isAbortingConnection = true;
        this.closeSession(session);
      }
    } else if (tcpHeader.isFIN()) {
      const key: string = VpnSession.connectionKey(VpnProtocol.TCP, destinationIP, destinationPort,
        sourceIP, sourcePort);
      const session: VpnSession | undefined = this.sessions.get(key);
      if (session === undefined) {
        this.ackFinAck(ipHeader, tcpHeader, null);
      }
    } else if (tcpHeader.isRST()) {
      const key: string = VpnSession.connectionKey(VpnProtocol.TCP, destinationIP, destinationPort,
        sourceIP, sourcePort);
      const session: VpnSession | undefined = this.sessions.get(key);
      if (session !== undefined) {
        session.isAbortingConnection = true;
        this.closeSession(session);
      }
    } else {
      hilog.debug(LOG_DOMAIN, LOG_TAG, 'unknown TCP flag');
    }
  }

  private handleUdpPacket(ipHeader: IP4Header, reader: VpnByteReader): void {
    const udpHeader = UDPPacketFactory.createUDPHeader(reader);
    if (udpHeader === null) {
      return;
    }
    if (udpHeader.destinationPort === 443) {
      // QUIC/HTTP3 走 UDP 443，无法经代理记录；回送 ICMP Port Unreachable
      // 诱导应用回退到 TCP（可被捕获），与 Charles/ProxyPin 的处理一致。
      this.quicBlockCount += 1;
      if (this.quicBlockCount <= 3 || this.quicBlockCount % 100 === 0) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'quic blocked #%{public}d dst %{public}s',
          this.quicBlockCount, PacketUtil.intToIPAddress(ipHeader.destinationIP));
      }
      this.writeToTun(ICMPPacketFactory.createPortUnreachable(ipHeader, udpHeader));
      return;
    }
    const key: string = VpnSession.connectionKey(VpnProtocol.UDP, ipHeader.destinationIP,
      udpHeader.destinationPort, ipHeader.sourceIP, udpHeader.sourcePort);
    let session: VpnSession | undefined = this.sessions.get(key);
    if (session === undefined) {
      this.evictIfNeeded();
      session = new VpnSession(VpnProtocol.UDP, ipHeader.sourceIP, udpHeader.sourcePort,
        ipHeader.destinationIP, udpHeader.destinationPort);
      this.sessions.set(key, session);
    }
    session.lastIpHeader = ipHeader;
    session.lastUdpHeader = udpHeader;
    const remaining: number = reader.remaining();
    session.queueDatagram(reader.readBytes(remaining).slice());
    this.setupUdpRelay(session);
    this.flushUdpQueue(session);
  }

  private replySynAck(ipHeader: IP4Header, tcpHeader: TCPHeader): void {
    const synAck = TCPPacketFactory.createSynAckPacketData(ipHeader, tcpHeader);
    const key: string = VpnSession.connectionKey(VpnProtocol.TCP, ipHeader.destinationIP,
      tcpHeader.destinationPort, ipHeader.sourceIP, tcpHeader.sourcePort);
    const existing: VpnSession | undefined = this.sessions.get(key);
    if (existing !== undefined && existing.lastIpHeader !== null) {
      if (existing.synSequence === tcpHeader.sequenceNumber && existing.synAckPacket !== null) {
        this.writeToTun(existing.synAckPacket);
        return;
      }
      this.closeSession(existing);
    }
    this.evictIfNeeded();
    const session: VpnSession = new VpnSession(VpnProtocol.TCP, ipHeader.sourceIP, tcpHeader.sourcePort,
      ipHeader.destinationIP, tcpHeader.destinationPort);
    this.sessions.set(key, session);
    session.maxSegmentSize = synAck.tcpHeader.maxSegmentSize;
    session.sendUnAck = synAck.tcpHeader.sequenceNumber;
    session.sendNext = (synAck.tcpHeader.sequenceNumber + 1) >>> 0;
    session.synSequence = tcpHeader.sequenceNumber;
    session.synAckPacket = synAck.packetData;
    session.recSequence = synAck.tcpHeader.ackNumber;
    session.lastIpHeader = ipHeader;
    session.lastTcpHeader = tcpHeader;
    this.writeToTun(synAck.packetData);
  }

  private initProxyConnect(session: VpnSession): void {
    if (session.isInitConnect) {
      return;
    }
    const payload: Uint8Array = session.peekSendingData(65540);
    const destIpStr: string = PacketUtil.intToIPAddress(session.destinationIp);
    let bypass: boolean = this.shouldBypassProxy(destIpStr);
    if (!bypass && VpnTunnel.isIncompleteProtocol(payload)) {
      return;
    }
    if (!bypass && this.params.proxyPassDomains.length > 0 && VpnTunnel.isSupportedProtocol(payload)) {
      const host = VpnHost.read(payload);
      if (host.incomplete) return;
      bypass = host.host.length > 0 && this.shouldBypassProxy(host.host);
    }
    session.isInitConnect = true;
    const useProxy: boolean = !bypass && VpnTunnel.isSupportedProtocol(payload);
    const host: string = useProxy ? this.params.proxyHost : destIpStr;
    const port: number = useProxy ? this.params.proxyPort : session.destinationPort;
    const tcpSocket: socket.TCPSocket = socket.constructTCPSocketInstance();
    session.tcpSocket = tcpSocket;
    tcpSocket.on('message', (info: socket.SocketMessageInfo) => {
      if (this.sessions.get(session.key) !== session) return;
      let bytes: Uint8Array = new Uint8Array(info.message);
      if (session.proxyConnecting) {
        const remaining: Uint8Array | null = this.readProxyConnectResponse(session, bytes);
        if (remaining === null) {
          return;
        }
        bytes = remaining;
      }
      session.addReceivedData(bytes);
      session.hasReceivedLastSegment = true;
      while (session.hasReceivedData()) {
        this.pushDataToClient(session);
      }
    });
    tcpSocket.on('close', () => {
      if (this.sessions.get(session.key) === session) {
        this.sendFinToClient(session);
        session.isAbortingConnection = true;
        this.closeSession(session);
      }
    });
    tcpSocket.on('error', (e: BusinessError) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'tcp socket error: %{public}s', e.message ?? '');
      if (this.sessions.get(session.key) === session) {
        this.sendRstForSession(session);
        this.closeSession(session);
      }
    });
    const connectOptions: socket.TCPConnectOptions = {
      address: {
        address: host,
        port: port,
        family: 1
      },
      timeout: 15000
    };
    tcpSocket.connect(connectOptions).then(() => {
      if (this.sessions.get(session.key) !== session) {
        this.closeSession(session);
        return;
      }
      if (useProxy) {
        // Carry the original IP and port before HTTP/TLS. Host and SNI may
        // omit the port, and IP-based TLS clients may omit SNI entirely.
        session.proxyConnecting = true;
        const authority: string = `${destIpStr}:${session.destinationPort}`;
        const transport: string = VpnTunnel.isTLSClientHello(payload) ? 'tls' : 'http';
        const header: string = `CONNECT ${authority} HTTP/1.1\r\nHost: ${authority}\r\nX-Aquascope-Transport: ${transport}\r\n\r\n`;
        const bytes: Uint8Array = new Uint8Array(header.length);
        for (let i: number = 0; i < header.length; i++) {
          bytes[i] = header.charCodeAt(i);
        }
        tcpSocket.send({ data: bytes.buffer }).catch((e: BusinessError) => {
          if (this.sessions.get(session.key) !== session) return;
          hilog.error(LOG_DOMAIN, LOG_TAG, 'proxy CONNECT failed: %{public}s', e.message ?? '');
          this.sendRstForSession(session);
          this.closeSession(session);
        });
      } else {
        session.isConnected = true;
        if (session.isDataForSendingReady && session.hasDataToSend()) {
          this.flushSendingData(session, 0);
        }
      }
    }).catch((e: BusinessError) => {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'tcp connect failed: %{public}s %{public}s', host, e.message ?? '');
      if (this.sessions.get(session.key) === session) {
        this.sendRstForSession(session);
        this.closeSession(session);
      }
    });
  }

  private readProxyConnectResponse(session: VpnSession, bytes: Uint8Array): Uint8Array | null {
    const buffer: Uint8Array = new Uint8Array(session.proxyConnectBuffer.length + bytes.length);
    buffer.set(session.proxyConnectBuffer);
    buffer.set(bytes, session.proxyConnectBuffer.length);
    let end: number = -1;
    for (let i: number = 3; i < buffer.length; i++) {
      if (buffer[i - 3] === 13 && buffer[i - 2] === 10 && buffer[i - 1] === 13 && buffer[i] === 10) {
        end = i + 1;
        break;
      }
    }
    if (end < 0 && buffer.length <= 16384) {
      session.proxyConnectBuffer = buffer;
      return null;
    }
    let header: string = '';
    for (let i: number = 0; i < end; i++) {
      header += String.fromCharCode(buffer[i]);
    }
    if (end < 0 || end > 16384 || !/^HTTP\/1\.[01] 2\d\d[ \r]/.test(header)) {
      this.sendRstForSession(session);
      this.closeSession(session);
      return null;
    }
    session.proxyConnectBuffer = new Uint8Array(0);
    session.proxyConnecting = false;
    session.isConnected = true;
    if (session.isDataForSendingReady && session.hasDataToSend()) {
      this.flushSendingData(session, 0);
    }
    return buffer.subarray(end);
  }

  private pushDataToDestination(session: VpnSession, tcpHeader: TCPHeader): void {
    session.isDataForSendingReady = true;
    session.timestampReplyTo = tcpHeader.timeStampSender;
    session.timestampSender = (Date.now() % 0x100000000) >>> 0;
    if (session.isConnected && session.hasDataToSend()) {
      this.flushSendingData(session, 0);
    }
  }

  private flushSendingData(session: VpnSession, retry: number): void {
    if (this.sessions.get(session.key) !== session) return;
    const tcpSocket = session.tcpSocket;
    if (tcpSocket === null || !session.isConnected || session.tcpFlushing) {
      return;
    }
    const data: Uint8Array | null = session.getSendingData();
    if (data === null) {
      session.isDataForSendingReady = false;
      return;
    }
    session.tcpFlushing = true;
    const sendOptions: socket.TCPSendOptions = {
      data: data.buffer
    };
    tcpSocket.send(sendOptions).then(() => {
      if (this.sessions.get(session.key) !== session) return;
      session.tcpFlushing = false;
      if (session.isAbortingConnection) {
        this.closeSession(session);
        return;
      }
      if (session.hasDataToSend() && session.isDataForSendingReady) {
        this.flushSendingData(session, 0);
      } else {
        session.isDataForSendingReady = false;
      }
    }).catch((e: BusinessError) => {
      if (this.sessions.get(session.key) !== session) return;
      if (retry < 50 && this.running && session.tcpSocket !== null && session.isConnected) {
        session.prependSendingData(data);
        setTimeout(() => {
          session.tcpFlushing = false;
          this.flushSendingData(session, retry + 1);
        }, 50);
      } else {
        session.tcpFlushing = false;
        hilog.error(LOG_DOMAIN, LOG_TAG, 'tcp send failed: %{public}s', e.message ?? '');
        this.sendRstForSession(session);
        this.closeSession(session);
      }
    });
  }

  private setupUdpRelay(session: VpnSession): void {
    if (session.udpSocket !== null) {
      return;
    }
    const udpSocket: socket.UDPSocket = socket.constructUDPSocketInstance();
    session.udpSocket = udpSocket;
    udpSocket.on('message', (info: socket.SocketMessageInfo) => {
      if (this.sessions.get(session.key) !== session) return;
      const ipHeader = session.lastIpHeader;
      const udpHeader = session.lastUdpHeader;
      if (ipHeader === null || udpHeader === null) {
        return;
      }
      const packet: Uint8Array = UDPPacketFactory.createResponsePacket(ipHeader, udpHeader,
        new Uint8Array(info.message));
      this.writeToTun(packet);
    });
    udpSocket.on('error', (e: BusinessError) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'udp socket error: %{public}s', e.message ?? '');
      this.closeSession(session);
    });
    udpSocket.on('close', () => {
      this.closeSession(session);
    });
    const bindAddr: socket.NetAddress = {
      address: '0.0.0.0',
      port: 0,
      family: 1
    };
    udpSocket.bind(bindAddr).then(() => {
      if (this.sessions.get(session.key) !== session) return;
      session.isConnected = true;
      this.flushUdpQueue(session);
    }).catch((e: BusinessError) => {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'udp bind failed: %{public}s', e.message ?? '');
      this.closeSession(session);
    });
  }

  private flushUdpQueue(session: VpnSession): void {
    if (session.udpSocket === null || !session.isConnected) {
      return;
    }
    if (this.udpFlushing.has(session.key)) {
      return;
    }
    const first: Uint8Array | null = session.shiftDatagram();
    if (first === null) {
      return;
    }
    this.udpFlushing.add(session.key);
    this.sendUdpDatagram(session, first, 0);
  }

  private sendUdpDatagram(session: VpnSession, datagram: Uint8Array, retry: number): void {
    if (this.sessions.get(session.key) !== session) return;
    const udpSocket = session.udpSocket;
    if (udpSocket === null) {
      return;
    }
    const address: socket.NetAddress = {
      address: PacketUtil.intToIPAddress(session.destinationIp),
      port: session.destinationPort,
      family: 1
    };
    const options: socket.UDPSendOptions = {
      data: datagram.buffer,
      address: address
    };
    udpSocket.send(options).then(() => {
      if (this.sessions.get(session.key) !== session) return;
      this.udpFlushing.delete(session.key);
      const next: Uint8Array | null = session.shiftDatagram();
      if (next !== null) {
        this.udpFlushing.add(session.key);
        this.sendUdpDatagram(session, next, 0);
      }
    }).catch((e: BusinessError) => {
      if (this.sessions.get(session.key) !== session) return;
      if (retry < 20 && this.running && session.udpSocket !== null) {
        setTimeout(() => {
          this.sendUdpDatagram(session, datagram, retry + 1);
        }, 50);
      } else {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'udp send failed: %{public}s', e.message ?? '');
        this.udpFlushing.delete(session.key);
        this.closeSession(session);
      }
    });
  }

  private pushDataToClient(session: VpnSession): void {
    const ipHeader = session.lastIpHeader;
    const tcpHeader = session.lastTcpHeader;
    if (ipHeader === null || tcpHeader === null) {
      return;
    }
    let max: number = session.maxSegmentSize - 60;
    if (max < 1) {
      max = 1024;
    }
    const packetBody: Uint8Array | null = session.getReceivedData(max);
    if (packetBody !== null && packetBody.length > 0) {
      const unAck: number = session.sendNext;
      session.sendNext = (session.sendNext + packetBody.length) >>> 0;
      const data: Uint8Array = TCPPacketFactory.createResponsePacketData(ipHeader, tcpHeader, packetBody,
        session.hasReceivedLastSegment, session.recSequence, unAck,
        session.timestampSender, session.timestampReplyTo);
      this.writeToTun(data);
    }
  }

  private sendFinToClient(session: VpnSession): void {
    const ipHeader = session.lastIpHeader;
    const tcpHeader = session.lastTcpHeader;
    if (ipHeader === null || tcpHeader === null) {
      return;
    }
    const data: Uint8Array = TCPPacketFactory.createFinData(ipHeader, tcpHeader, session.recSequence,
      session.sendNext, session.timestampSender, session.timestampReplyTo);
    this.writeToTun(data);
  }

  private sendRstForSession(session: VpnSession): void {
    const ipHeader = session.lastIpHeader;
    const tcpHeader = session.lastTcpHeader;
    if (ipHeader !== null && tcpHeader !== null) {
      this.writeToTun(TCPPacketFactory.createRstData(ipHeader, tcpHeader, 0));
    }
  }

  private sendAck(ipHeader: IP4Header, tcpHeader: TCPHeader, acceptedDataLength: number, session: VpnSession): void {
    const ackNumber: number = (session.recSequence + acceptedDataLength) >>> 0;
    session.recSequence = ackNumber;
    this.writeToTun(TCPPacketFactory.createResponseAckData(ipHeader, tcpHeader, ackNumber));
  }

  private resendAck(session: VpnSession): void {
    const ipHeader = session.lastIpHeader;
    const tcpHeader = session.lastTcpHeader;
    if (ipHeader !== null && tcpHeader !== null) {
      this.writeToTun(TCPPacketFactory.createResponseAckData(ipHeader, tcpHeader, session.recSequence));
    }
  }

  private sendAckForDisorder(ipHeader: IP4Header, tcpHeader: TCPHeader, expectedSequence: number): void {
    this.writeToTun(TCPPacketFactory.createResponseAckData(ipHeader, tcpHeader, expectedSequence));
  }

  private acceptAck(tcpHeader: TCPHeader, session: VpnSession): void {
    if (tcpHeader.ackNumber > session.sendUnAck || tcpHeader.ackNumber === session.sendNext) {
      session.sendUnAck = tcpHeader.ackNumber;
      session.timestampReplyTo = tcpHeader.timeStampSender;
      session.timestampSender = (Date.now() % 0x100000000) >>> 0;
    }
  }

  private sendRstPacket(ipHeader: IP4Header, tcpHeader: TCPHeader, dataLength: number): void {
    this.writeToTun(TCPPacketFactory.createRstData(ipHeader, tcpHeader, dataLength));
  }

  private sendLastAck(ipHeader: IP4Header, tcpHeader: TCPHeader): void {
    this.writeToTun(TCPPacketFactory.createResponseAckData(ipHeader, tcpHeader,
      (tcpHeader.sequenceNumber + 1) >>> 0));
  }

  private ackFinAck(ipHeader: IP4Header, tcpHeader: TCPHeader, session: VpnSession | null): void {
    const ack: number = (tcpHeader.sequenceNumber + 1) >>> 0;
    const seq: number = tcpHeader.ackNumber;
    this.writeToTun(TCPPacketFactory.createFinAckData(ipHeader, tcpHeader, ack, seq, true, true));
    if (session !== null) {
      this.closeSession(session);
    }
  }

  private sendFinAck(ipHeader: IP4Header, tcpHeader: TCPHeader, session: VpnSession): void {
    const ack: number = tcpHeader.sequenceNumber;
    const seq: number = tcpHeader.ackNumber;
    this.writeToTun(TCPPacketFactory.createFinAckData(ipHeader, tcpHeader, ack, seq, true, false));
    session.sendNext = (seq + 1) >>> 0;
    session.isClosingConnection = false;
  }

  private closeSession(session: VpnSession): void {
    if (this.sessions.get(session.key) === session) {
      this.sessions.delete(session.key);
      this.udpFlushing.delete(session.key);
    }
    session.isConnected = false;
    session.isAbortingConnection = true;
    const tcpSocket = session.tcpSocket;
    if (tcpSocket !== null) {
      session.tcpSocket = null;
      tcpSocket.off('message');
      tcpSocket.off('close');
      tcpSocket.off('error');
      tcpSocket.close().catch(() => {
      });
    }
    const udpSocket = session.udpSocket;
    if (udpSocket !== null) {
      session.udpSocket = null;
      udpSocket.off('message');
      udpSocket.off('close');
      udpSocket.off('error');
      udpSocket.close().catch(() => {
      });
    }
  }

  private evictIfNeeded(): void {
    if (this.sessions.size < VpnTunnel.MAX_SESSIONS) {
      return;
    }
    let oldestKey: string | null = null;
    this.sessions.forEach((value: VpnSession, key: string) => {
      if (oldestKey === null) {
        oldestKey = key;
      }
    });
    if (oldestKey !== null) {
      const oldest: VpnSession | undefined = this.sessions.get(oldestKey);
      if (oldest !== undefined) {
        this.closeSession(oldest);
      }
    }
  }

  private shouldBypassProxy(destinationIP: string): boolean {
    for (const domain of this.params.proxyPassDomains) {
      const trimmed: string = domain.trim().toLowerCase().replace(/\.$/, '');
      if (trimmed.length === 0) {
        continue;
      }
      if (trimmed === 'localhost' && (destinationIP === '127.0.0.1' || destinationIP === 'localhost')) {
        return true;
      }
      if (trimmed.indexOf('/') >= 0) {
        if (this.matchesCidr(destinationIP, trimmed)) {
          return true;
        }
      } else if (trimmed.startsWith('*.')) {
        if (destinationIP.endsWith(trimmed.substring(1))) {
          return true;
        }
      } else if (trimmed.indexOf('*') >= 0) {
        const pattern: RegExp = new RegExp('^' + trimmed.split('*')
          .map((part: string) => part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('.*') + '$');
        if (pattern.test(destinationIP)) {
          return true;
        }
      } else if (destinationIP === trimmed) {
        return true;
      }
    }
    return false;
  }

  private matchesCidr(ip: string, cidr: string): boolean {
    const parts: string[] = cidr.split('/');
    if (parts.length !== 2) {
      return false;
    }
    const prefixLength: number = Number(parts[1]);
    if (!/^\d+$/.test(parts[1]) || Number.isNaN(prefixLength) || prefixLength < 0 || prefixLength > 32) {
      return false;
    }
    const ipInt: number = VpnTunnel.ipToInt(ip);
    const networkInt: number = VpnTunnel.ipToInt(parts[0]);
    if (ipInt < 0 || networkInt < 0) {
      return false;
    }
    const mask: number = prefixLength === 0 ? 0 : ((-1 << (32 - prefixLength)) >>> 0);
    return ((ipInt & mask) >>> 0) === ((networkInt & mask) >>> 0);
  }

  private static ipToInt(ip: string): number {
    const parts: string[] = ip.split('.');
    if (parts.length !== 4) {
      return -1;
    }
    let value: number = 0;
    for (const part of parts) {
      const n: number = Number(part);
      if (!/^\d{1,3}$/.test(part) || Number.isNaN(n) || n < 0 || n > 255) {
        return -1;
      }
      value = ((value << 8) | n) >>> 0;
    }
    return value;
  }

  private static isSupportedProtocol(payload: Uint8Array): boolean {
    if (VpnTunnel.isTLSClientHello(payload)) {
      return true;
    }
    for (const method of VpnTunnel.HTTP_METHODS) {
      if (payload.length < method.length) {
        continue;
      }
      let matched: boolean = true;
      for (let i: number = 0; i < method.length; i++) {
        let ch: number = payload[i];
        if (ch >= 97 && ch <= 122) {
          ch -= 32;
        }
        if (ch !== method.charCodeAt(i)) {
          matched = false;
          break;
        }
      }
      if (matched) {
        return true;
      }
    }
    return false;
  }

  private static isIncompleteProtocol(payload: Uint8Array): boolean {
    if (payload.length === 0) {
      return true;
    }
    if (payload[0] === 0x16 && (payload.length < 2 || payload[1] === 0x03)) {
      if (payload.length < 5) {
        return true;
      }
      const recordLength: number = 5 + ((payload[3] << 8) | payload[4]);
      return payload.length < recordLength;
    }
    for (const method of VpnTunnel.HTTP_METHODS) {
      let prefix: boolean = true;
      for (let i: number = 0; i < Math.min(method.length, payload.length); i++) {
        let ch: number = payload[i];
        if (ch >= 97 && ch <= 122) {
          ch -= 32;
        }
        if (ch !== method.charCodeAt(i)) {
          prefix = false;
          break;
        }
      }
      if (prefix && payload.length < method.length) {
        return true;
      }
    }
    return false;
  }

  private static isTLSClientHello(data: Uint8Array): boolean {
    if (data.length < 43) {
      return false;
    }
    return data[0] === 0x16 && data[1] === 0x03 && data[5] === 0x01 && data[9] === 0x03;
  }
}
