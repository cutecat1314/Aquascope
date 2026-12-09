import { socket } from '@kit.NetworkKit';
import { IP4Header, PacketUtil, TCPHeader, UDPHeader } from './VpnPacket';

/**
 * 会话协议类型
 */
export enum VpnProtocol {
  TCP = 0,
  UDP = 1
}

/**
 * VPN 客户端连接会话（移植自 Connection.kt）
 */
export class VpnSession {
  readonly protocol: VpnProtocol;
  readonly sourceIp: number;
  readonly sourcePort: number;
  readonly destinationIp: number;
  readonly destinationPort: number;
  readonly key: string;

  lastIpHeader: IP4Header | null = null;
  lastTcpHeader: TCPHeader | null = null;
  lastUdpHeader: UDPHeader | null = null;

  // 远端 → 客户端的待发数据分片队列
  private receivingChunks: Uint8Array[] = [];
  private receivingLength: number = 0;
  // 客户端 → 远端的待发数据
  private sendingChunks: Uint8Array[] = [];
  private sendingLength: number = 0;

  hasReceivedLastSegment: boolean = false;
  isInitConnect: boolean = false;
  isConnected: boolean = false;
  recSequence: number = 0;
  maxSegmentSize: number = 0;
  sendUnAck: number = 0;
  sendNext: number = 0;
  synSequence: number = 0;
  synAckPacket: Uint8Array | null = null;
  isClosingConnection: boolean = false;
  isDataForSendingReady: boolean = false;
  tcpFlushing: boolean = false;
  proxyConnecting: boolean = false;
  proxyConnectBuffer: Uint8Array = new Uint8Array(0);
  isAbortingConnection: boolean = false;
  isAckedToFin: boolean = false;
  timestampSender: number = 0;
  timestampReplyTo: number = 0;

  tcpSocket: socket.TCPSocket | null = null;
  udpSocket: socket.UDPSocket | null = null;

  constructor(protocol: VpnProtocol, sourceIp: number, sourcePort: number,
    destinationIp: number, destinationPort: number) {
    this.protocol = protocol;
    this.sourceIp = sourceIp;
    this.sourcePort = sourcePort;
    this.destinationIp = destinationIp;
    this.destinationPort = destinationPort;
    this.key = VpnSession.connectionKey(protocol, destinationIp, destinationPort, sourceIp, sourcePort);
  }

  static connectionKey(protocol: VpnProtocol, destIp: number, destPort: number,
    srcIp: number, srcPort: number): string {
    return `${protocol}|${PacketUtil.intToIPAddress(srcIp)}:${srcPort}` +
      `->${PacketUtil.intToIPAddress(destIp)}:${destPort}`;
  }

  addReceivedData(chunk: Uint8Array): void {
    if (chunk.length === 0) {
      return;
    }
    this.receivingChunks.push(chunk);
    this.receivingLength += chunk.length;
  }

  hasReceivedData(): boolean {
    return this.receivingLength > 0;
  }

  getReceivedData(maxSize: number): Uint8Array | null {
    if (this.receivingLength === 0) {
      return null;
    }
    const size: number = Math.min(maxSize, this.receivingLength);
    const out: Uint8Array = new Uint8Array(size);
    let filled: number = 0;
    while (filled < size && this.receivingChunks.length > 0) {
      const chunk: Uint8Array = this.receivingChunks[0];
      const need: number = size - filled;
      if (chunk.length <= need) {
        out.set(chunk, filled);
        filled += chunk.length;
        this.receivingChunks.shift();
        this.receivingLength -= chunk.length;
      } else {
        out.set(chunk.subarray(0, need), filled);
        this.receivingChunks[0] = chunk.subarray(need);
        this.receivingLength -= need;
        filled = size;
      }
    }
    return out;
  }

  addSendingData(chunk: Uint8Array): number {
    if (chunk.length === 0) {
      return 0;
    }
    this.sendingChunks.push(chunk);
    this.sendingLength += chunk.length;
    return chunk.length;
  }

  hasDataToSend(): boolean {
    return this.sendingLength > 0;
  }

  peekSendingData(maxSize: number): Uint8Array {
    const result: Uint8Array = new Uint8Array(Math.min(maxSize, this.sendingLength));
    let offset: number = 0;
    for (const chunk of this.sendingChunks) {
      const count: number = Math.min(chunk.length, result.length - offset);
      result.set(chunk.subarray(0, count), offset);
      offset += count;
      if (offset === result.length) {
        break;
      }
    }
    return result;
  }

  getSendingData(): Uint8Array | null {
    if (this.sendingLength === 0) {
      return null;
    }
    const out: Uint8Array = new Uint8Array(this.sendingLength);
    let filled: number = 0;
    for (const chunk of this.sendingChunks) {
      out.set(chunk, filled);
      filled += chunk.length;
    }
    this.sendingChunks = [];
    this.sendingLength = 0;
    return out;
  }

  prependSendingData(chunk: Uint8Array): void {
    if (chunk.length === 0) {
      return;
    }
    this.sendingChunks.unshift(chunk);
    this.sendingLength += chunk.length;
  }

  // UDP 数据报队列：每个元素是一个完整数据报，不合并
  queueDatagram(datagram: Uint8Array): void {
    this.sendingChunks.push(datagram);
    this.sendingLength += datagram.length;
  }

  shiftDatagram(): Uint8Array | null {
    const first: Uint8Array | undefined = this.sendingChunks.shift();
    if (first === undefined) {
      return null;
    }
    this.sendingLength -= first.length;
    return first;
  }
}
