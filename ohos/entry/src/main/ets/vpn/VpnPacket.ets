import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN: number = 0x0701;
const LOG_TAG: string = 'VpnPacket';

/**
 * 大端序字节流读取器，替代 Java ByteBuffer 解析 TUN 数据包
 */
export class VpnByteReader {
  private data: Uint8Array;
  private pos: number = 0;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  remaining(): number {
    return this.data.length - this.pos;
  }

  limitRemaining(length: number): void {
    this.data = this.data.subarray(0, this.pos + length);
  }

  position(): number {
    return this.pos;
  }

  readUByte(): number {
    const v: number = this.data[this.pos];
    this.pos += 1;
    return v;
  }

  readUShort(): number {
    const v: number = ((this.data[this.pos] << 8) | this.data[this.pos + 1]) & 0xFFFF;
    this.pos += 2;
    return v;
  }

  readUInt(): number {
    const v: number = (((this.data[this.pos] << 24) |
      (this.data[this.pos + 1] << 16) |
      (this.data[this.pos + 2] << 8) |
      this.data[this.pos + 3]) >>> 0);
    this.pos += 4;
    return v;
  }

  readBytes(count: number): Uint8Array {
    const arr: Uint8Array = this.data.subarray(this.pos, this.pos + count);
    this.pos += count;
    return arr;
  }

  skip(count: number): void {
    this.pos += count;
  }
}

/**
 * IPv4 报头数据结构（移植自 IP4Header.kt）
 */
export class IP4Header {
  ipVersion: number = 4;
  internetHeaderLength: number = 0;
  diffTypeOfService: number = 0;
  ecn: number = 0;
  totalLength: number = 0;
  identification: number = 0;
  mayFragment: boolean = false;
  lastFragment: boolean = false;
  fragmentOffset: number = 0;
  timeToLive: number = 0;
  protocol: number = 0;
  headerChecksum: number = 0;
  sourceIP: number = 0;
  destinationIP: number = 0;

  getIPHeaderLength(): number {
    return this.internetHeaderLength * 4;
  }

  copy(): IP4Header {
    const header = new IP4Header();
    header.ipVersion = this.ipVersion;
    header.internetHeaderLength = this.internetHeaderLength;
    header.diffTypeOfService = this.diffTypeOfService;
    header.ecn = this.ecn;
    header.totalLength = this.totalLength;
    header.identification = this.identification;
    header.mayFragment = this.mayFragment;
    header.lastFragment = this.lastFragment;
    header.fragmentOffset = this.fragmentOffset;
    header.timeToLive = this.timeToLive;
    header.protocol = this.protocol;
    header.headerChecksum = this.headerChecksum;
    header.sourceIP = this.sourceIP;
    header.destinationIP = this.destinationIP;
    return header;
  }

  toBytes(): Uint8Array {
    const bytes = new Uint8Array(this.getIPHeaderLength());
    bytes[0] = ((this.ipVersion << 4) + this.internetHeaderLength) & 0xFF;
    bytes[1] = ((this.diffTypeOfService << 2) + (this.ecn & 0xFF)) & 0xFF;
    bytes[2] = (this.totalLength >>> 8) & 0xFF;
    bytes[3] = this.totalLength & 0xFF;
    bytes[4] = (this.identification >>> 8) & 0xFF;
    bytes[5] = this.identification & 0xFF;
    const flag: number = (this.mayFragment ? 0x40 : 0x00) | (this.lastFragment ? 0x20 : 0x00);
    bytes[6] = (((this.fragmentOffset >>> 8) & 0x1F) | flag) & 0xFF;
    bytes[7] = this.fragmentOffset & 0xFF;
    bytes[8] = this.timeToLive & 0xFF;
    bytes[9] = this.protocol & 0xFF;
    bytes[10] = (this.headerChecksum >>> 8) & 0xFF;
    bytes[11] = this.headerChecksum & 0xFF;
    bytes[12] = (this.sourceIP >>> 24) & 0xFF;
    bytes[13] = (this.sourceIP >>> 16) & 0xFF;
    bytes[14] = (this.sourceIP >>> 8) & 0xFF;
    bytes[15] = this.sourceIP & 0xFF;
    bytes[16] = (this.destinationIP >>> 24) & 0xFF;
    bytes[17] = (this.destinationIP >>> 16) & 0xFF;
    bytes[18] = (this.destinationIP >>> 8) & 0xFF;
    bytes[19] = this.destinationIP & 0xFF;
    return bytes;
  }
}

/**
 * TCP 报头数据结构（移植自 TCPHeader.kt）
 */
export class TCPHeader {
  sourcePort: number = 0;
  destinationPort: number = 0;
  sequenceNumber: number = 0;
  ackNumber: number = 0;
  dataOffset: number = 0;
  isNS: boolean = false;
  flags: number = 0;
  windowSize: number = 0;
  checksum: number = 0;
  urgentPointer: number = 0;
  options: Uint8Array | null = null;

  // TCP 选项解析结果
  maxSegmentSize: number = 0;
  windowScale: number = 0;
  timeStampSender: number = 0;
  timeStampReplyTo: number = 0;

  isSYN(): boolean {
    return (this.flags & 0x02) !== 0;
  }

  isFIN(): boolean {
    return (this.flags & 0x01) !== 0;
  }

  isRST(): boolean {
    return (this.flags & 0x04) !== 0;
  }

  isPSH(): boolean {
    return (this.flags & 0x08) !== 0;
  }

  isACK(): boolean {
    return (this.flags & 0x10) !== 0;
  }

  setIsRST(value: boolean): void {
    this.flags = value ? (this.flags | 0x04) : (this.flags & 0xFB);
  }

  setIsSYN(value: boolean): void {
    this.flags = value ? (this.flags | 0x02) : (this.flags & 0xFD);
  }

  setIsFIN(value: boolean): void {
    this.flags = value ? (this.flags | 0x01) : (this.flags & 0xFE);
  }

  setIsPSH(value: boolean): void {
    this.flags = value ? (this.flags | 0x08) : (this.flags & 0xF7);
  }

  setIsACK(value: boolean): void {
    this.flags = value ? (this.flags | 0x10) : (this.flags & 0xEF);
  }

  getTCPHeaderLength(): number {
    return this.dataOffset * 4;
  }

  copy(): TCPHeader {
    const header = new TCPHeader();
    header.sourcePort = this.sourcePort;
    header.destinationPort = this.destinationPort;
    header.sequenceNumber = this.sequenceNumber;
    header.ackNumber = this.ackNumber;
    header.dataOffset = this.dataOffset;
    header.isNS = this.isNS;
    header.flags = this.flags;
    header.windowSize = this.windowSize;
    header.checksum = this.checksum;
    header.urgentPointer = this.urgentPointer;
    if (this.options !== null) {
      header.options = new Uint8Array(this.options);
    }
    header.maxSegmentSize = this.maxSegmentSize;
    header.windowScale = this.windowScale;
    header.timeStampSender = this.timeStampSender;
    header.timeStampReplyTo = this.timeStampReplyTo;
    return header;
  }

  toBytes(): Uint8Array {
    const bytes = new Uint8Array(this.getTCPHeaderLength());
    bytes[0] = (this.sourcePort >>> 8) & 0xFF;
    bytes[1] = this.sourcePort & 0xFF;
    bytes[2] = (this.destinationPort >>> 8) & 0xFF;
    bytes[3] = this.destinationPort & 0xFF;
    bytes[4] = (this.sequenceNumber >>> 24) & 0xFF;
    bytes[5] = (this.sequenceNumber >>> 16) & 0xFF;
    bytes[6] = (this.sequenceNumber >>> 8) & 0xFF;
    bytes[7] = this.sequenceNumber & 0xFF;
    bytes[8] = (this.ackNumber >>> 24) & 0xFF;
    bytes[9] = (this.ackNumber >>> 16) & 0xFF;
    bytes[10] = (this.ackNumber >>> 8) & 0xFF;
    bytes[11] = this.ackNumber & 0xFF;
    bytes[12] = (((this.dataOffset << 4) & 0xF0) | (this.isNS ? 0x01 : 0x00)) & 0xFF;
    bytes[13] = this.flags & 0xFF;
    bytes[14] = (this.windowSize >>> 8) & 0xFF;
    bytes[15] = this.windowSize & 0xFF;
    bytes[16] = (this.checksum >>> 8) & 0xFF;
    bytes[17] = this.checksum & 0xFF;
    bytes[18] = (this.urgentPointer >>> 8) & 0xFF;
    bytes[19] = this.urgentPointer & 0xFF;
    return bytes;
  }
}

/**
 * UDP 报头数据结构（移植自 UDPHeader.kt）
 */
export class UDPHeader {
  sourcePort: number = 0;
  destinationPort: number = 0;
  length: number = 0;
  checksum: number = 0;
}

/**
 * 数据包工具（移植自 PacketUtil.kt）
 */
export class PacketUtil {
  private static packetId: number = 0;

  static getPacketId(): number {
    PacketUtil.packetId = (PacketUtil.packetId + 1) & 0xFFFF;
    return PacketUtil.packetId;
  }

  static intToIPAddress(value: number): string {
    return `${(value >>> 24) & 0xFF}.${(value >>> 16) & 0xFF}.${(value >>> 8) & 0xFF}.${value & 0xFF}`;
  }

  private static sumWords(sum: number, data: Uint8Array, offset: number, length: number): number {
    let s: number = sum;
    let i: number = offset;
    const end: number = offset + length;
    while (i + 1 < end) {
      s += ((data[i] << 8) | data[i + 1]) & 0xFFFF;
      i += 2;
    }
    if (i < end) {
      s += (data[i] << 8) & 0xFF00;
    }
    return s;
  }

  private static foldChecksum(sum: number): number {
    let s: number = sum;
    while (s > 0xFFFF) {
      s = (s & 0xFFFF) + (s >>> 16);
    }
    return (~s) & 0xFFFF;
  }

  static calculateChecksum(data: Uint8Array, offset: number, length: number): number {
    return PacketUtil.foldChecksum(PacketUtil.sumWords(0, data, offset, length));
  }

  static calculateTCPHeaderChecksum(data: Uint8Array, offset: number, tcpLength: number,
    destIp: number, sourceIp: number): number {
    let sum: number = 0;
    sum += (sourceIp >>> 16) & 0xFFFF;
    sum += sourceIp & 0xFFFF;
    sum += (destIp >>> 16) & 0xFFFF;
    sum += destIp & 0xFFFF;
    sum += 6; // TCP 协议号
    sum += tcpLength & 0xFFFF;
    sum = PacketUtil.sumWords(sum, data, offset, tcpLength);
    return PacketUtil.foldChecksum(sum);
  }
}

/**
 * IPv4 报文解析（移植自 IPPacketFactory）
 */
export class IPPacketFactory {
  private static readonly IP4_HEADER_SIZE: number = 20;
  private static readonly IP4_VERSION: number = 0x04;

  static createIP4Header(reader: VpnByteReader): IP4Header | null {
    const available: number = reader.remaining();
    if (reader.remaining() < IPPacketFactory.IP4_HEADER_SIZE) {
      return null;
    }
    const versionAndHeaderLength: number = reader.readUByte();
    const ipVersion: number = (versionAndHeaderLength >> 4) & 0x0F;
    if (ipVersion !== IPPacketFactory.IP4_VERSION) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'invalid IP version: %{public}d', ipVersion);
      return null;
    }
    const header = new IP4Header();
    header.ipVersion = ipVersion;
    header.internetHeaderLength = versionAndHeaderLength & 0x0F;
    const typeOfService: number = reader.readUByte();
    header.diffTypeOfService = (typeOfService >> 2) & 0x3F;
    header.ecn = typeOfService & 0x03;
    header.totalLength = reader.readUShort();
    header.identification = reader.readUShort();
    const flagsAndFragmentOffset: number = reader.readUShort();
    header.mayFragment = (flagsAndFragmentOffset & 0x4000) !== 0;
    header.lastFragment = (flagsAndFragmentOffset & 0x2000) !== 0;
    header.fragmentOffset = flagsAndFragmentOffset & 0x1FFF;
    header.timeToLive = reader.readUByte();
    header.protocol = reader.readUByte();
    header.headerChecksum = reader.readUShort();
    header.sourceIP = reader.readUInt();
    header.destinationIP = reader.readUInt();
    const headerLength: number = header.getIPHeaderLength();
    if (header.internetHeaderLength < 5 || headerLength > header.totalLength || header.totalLength > available) {
      return null;
    }
    if (header.internetHeaderLength > 5) {
      // 丢弃 IP 选项
      reader.skip((header.internetHeaderLength - 5) * 4);
    }
    reader.limitRemaining(header.totalLength - headerLength);
    return header;
  }
}

/**
 * TCP 报文解析与构造（移植自 TCPPacketFactory.kt）
 */
export class TCPPacketFactory {
  private static readonly TCP_HEADER_LENGTH: number = 20;

  static createTCPHeader(reader: VpnByteReader): TCPHeader | null {
    if (reader.remaining() < TCPPacketFactory.TCP_HEADER_LENGTH) {
      return null;
    }
    const header = new TCPHeader();
    header.sourcePort = reader.readUShort();
    header.destinationPort = reader.readUShort();
    header.sequenceNumber = reader.readUInt();
    header.ackNumber = reader.readUInt();
    const dataOffsetAndReserved: number = reader.readUByte();
    header.dataOffset = (dataOffsetAndReserved & 0xF0) >> 4;
    if (header.dataOffset < 5) return null;
    header.isNS = (dataOffsetAndReserved & 0x01) > 0;
    header.flags = reader.readUByte();
    header.windowSize = reader.readUShort();
    header.checksum = reader.readUShort();
    header.urgentPointer = reader.readUShort();
    const optionsSize: number = header.dataOffset - 5;
    if (optionsSize > 0) {
      if (reader.remaining() < optionsSize * 4) {
        return null;
      }
      header.options = reader.readBytes(optionsSize * 4);
      if (!TCPPacketFactory.parseOptions(header)) return null;
    }
    return header;
  }

  private static parseOptions(header: TCPHeader): boolean {
    const options = header.options;
    if (options === null) {
      return true;
    }
    let index: number = 0;
    while (index < options.length) {
      const kind: number = options[index];
      index += 1;
      if (kind === 0) return true; // END: remaining bytes are padding.
      if (kind === 1) continue; // NOP has no length byte.
      if (index >= options.length) {
        return false;
      }
      const size: number = options[index];
      index += 1;
      if (size < 2 || size - 2 > options.length - index) return false;
      const next: number = index + size - 2;
      if (kind === 2) { // MSS
        if (size !== 4) return false;
        header.maxSegmentSize = ((options[index] << 8) | options[index + 1]) & 0xFFFF;
      } else if (kind === 3) { // window scale
        if (size !== 3) return false;
        header.windowScale = options[index];
      } else if (kind === 4) { // SACK permitted
        if (size !== 2) return false;
      } else if (kind === 8) { // timestamps
        if (size !== 10) return false;
        header.timeStampSender = (((options[index] << 24) |
          (options[index + 1] << 16) |
          (options[index + 2] << 8) |
          options[index + 3]) >>> 0);
        header.timeStampReplyTo = (((options[index + 4] << 24) |
          (options[index + 5] << 16) |
          (options[index + 6] << 8) |
          options[index + 7]) >>> 0);
      }
      index = next;
    }
    return true;
  }

  static createRstData(ipHeader: IP4Header, tcpHeader: TCPHeader, dataLength: number): Uint8Array {
    const ip = ipHeader.copy();
    const tcp = tcpHeader.copy();
    let ackNumber: number = 0;
    let seqNumber: number = 0;
    if (tcp.ackNumber > 0) {
      seqNumber = tcp.ackNumber;
    } else {
      ackNumber = (tcp.sequenceNumber + dataLength) >>> 0;
    }
    tcp.ackNumber = ackNumber;
    tcp.sequenceNumber = seqNumber;
    TCPPacketFactory.flipIp(ip, tcp);
    ip.identification = 0;
    tcp.flags = 0;
    tcp.isNS = false;
    tcp.setIsRST(true);
    tcp.dataOffset = 5;
    tcp.options = null;
    tcp.windowSize = 0;
    ip.totalLength = ip.getIPHeaderLength() + tcp.getTCPHeaderLength();
    return TCPPacketFactory.createPacketData(ip, tcp, null);
  }

  static createResponsePacketData(ipHeader: IP4Header, tcpHeader: TCPHeader, packetData: Uint8Array | null,
    isPsh: boolean, ackNumber: number, seqNumber: number, timeSender: number, timeReplyTo: number): Uint8Array {
    const ip = ipHeader.copy();
    const tcp = tcpHeader.copy();
    TCPPacketFactory.flipIp(ip, tcp);
    tcp.ackNumber = ackNumber;
    tcp.sequenceNumber = seqNumber;
    ip.identification = PacketUtil.getPacketId();
    tcp.setIsACK(true);
    tcp.setIsSYN(false);
    tcp.setIsPSH(isPsh);
    tcp.setIsFIN(false);
    tcp.timeStampSender = timeSender;
    tcp.timeStampReplyTo = timeReplyTo;
    tcp.dataOffset = 5;
    tcp.options = null;
    let totalLength: number = ip.getIPHeaderLength() + tcp.getTCPHeaderLength();
    if (packetData !== null) {
      totalLength += packetData.length;
    }
    ip.totalLength = totalLength;
    return TCPPacketFactory.createPacketData(ip, tcp, packetData);
  }

  static createResponseAckData(ipHeader: IP4Header, tcpHeader: TCPHeader, ackToClient: number): Uint8Array {
    const ip = ipHeader.copy();
    const tcp = tcpHeader.copy();
    TCPPacketFactory.flipIp(ip, tcp);
    const seqNumber: number = tcp.ackNumber;
    tcp.ackNumber = ackToClient;
    tcp.sequenceNumber = seqNumber;
    ip.identification = PacketUtil.getPacketId();
    tcp.setIsACK(true);
    tcp.setIsSYN(false);
    tcp.setIsPSH(false);
    tcp.setIsFIN(false);
    tcp.dataOffset = 5;
    tcp.options = null;
    ip.totalLength = ip.getIPHeaderLength() + tcp.getTCPHeaderLength();
    return TCPPacketFactory.createPacketData(ip, tcp, null);
  }

  static createFinAckData(ipHeader: IP4Header, tcpHeader: TCPHeader, ackToClient: number,
    seqToClient: number, isFin: boolean, isAck: boolean): Uint8Array {
    const ip = ipHeader.copy();
    const tcp = tcpHeader.copy();
    TCPPacketFactory.flipIp(ip, tcp);
    tcp.ackNumber = ackToClient;
    tcp.sequenceNumber = seqToClient;
    ip.identification = PacketUtil.getPacketId();
    tcp.setIsACK(isAck);
    tcp.setIsSYN(false);
    tcp.setIsPSH(false);
    tcp.setIsFIN(isFin);
    tcp.dataOffset = 5;
    tcp.options = null;
    ip.totalLength = ip.getIPHeaderLength() + tcp.getTCPHeaderLength();
    return TCPPacketFactory.createPacketData(ip, tcp, null);
  }

  static createFinData(ipHeader: IP4Header, tcpHeader: TCPHeader,
    ackNumber: number, seqNumber: number, timeSender: number, timeReplyTo: number): Uint8Array {
    const ip = ipHeader.copy();
    const tcp = tcpHeader.copy();
    TCPPacketFactory.flipIp(ip, tcp);
    tcp.ackNumber = ackNumber;
    tcp.sequenceNumber = seqNumber;
    ip.identification = PacketUtil.getPacketId();
    tcp.timeStampReplyTo = timeReplyTo;
    tcp.timeStampSender = timeSender;
    tcp.flags = 0;
    tcp.isNS = false;
    tcp.setIsACK(true);
    tcp.setIsFIN(true);
    tcp.dataOffset = 5;
    tcp.options = null;
    tcp.windowSize = 0;
    ip.totalLength = ip.getIPHeaderLength() + tcp.getTCPHeaderLength();
    return TCPPacketFactory.createPacketData(ip, tcp, null);
  }

  /**
   * SYN-ACK 数据包，附带生成的服务端初始序列号
   */
  static createSynAckPacketData(ipHeader: IP4Header, tcpHeader: TCPHeader): SynAckResult {
    const ip = ipHeader.copy();
    const tcp = tcpHeader.copy();
    TCPPacketFactory.flipIp(ip, tcp);
    tcp.ackNumber = (tcpHeader.sequenceNumber + 1) >>> 0;
    const seqNumber: number = Math.floor(Math.random() * 100000);
    tcp.sequenceNumber = seqNumber;
    tcp.setIsACK(true);
    tcp.setIsSYN(true);
    tcp.timeStampReplyTo = tcp.timeStampSender;
    tcp.dataOffset = 5;
    tcp.options = null;
    ip.totalLength = ip.getIPHeaderLength() + tcp.getTCPHeaderLength();
    const result = new SynAckResult();
    result.tcpHeader = tcp;
    result.packetData = TCPPacketFactory.createPacketData(ip, tcp, null);
    return result;
  }

  private static flipIp(ip: IP4Header, tcp: TCPHeader): void {
    const sourceIp: number = ip.destinationIP;
    const destIp: number = ip.sourceIP;
    const sourcePort: number = tcp.destinationPort;
    const destPort: number = tcp.sourcePort;
    ip.destinationIP = destIp;
    ip.sourceIP = sourceIp;
    tcp.destinationPort = destPort;
    tcp.sourcePort = sourcePort;
  }

  private static createPacketData(ipHeader: IP4Header, tcpHeader: TCPHeader, data: Uint8Array | null): Uint8Array {
    const dataLength: number = data !== null ? data.length : 0;
    const ipBuffer: Uint8Array = ipHeader.toBytes();
    const tcpBuffer: Uint8Array = tcpHeader.toBytes();
    const packet: Uint8Array = new Uint8Array(ipBuffer.length + tcpBuffer.length + dataLength);
    packet.set(ipBuffer, 0);
    packet.set(tcpBuffer, ipBuffer.length);
    if (data !== null && dataLength > 0) {
      packet.set(data, ipBuffer.length + tcpBuffer.length);
    }
    // 计算前先清零 IP 校验和
    packet[10] = 0;
    packet[11] = 0;
    const ipChecksum: number = PacketUtil.calculateChecksum(packet, 0, ipBuffer.length);
    packet[10] = (ipChecksum >>> 8) & 0xFF;
    packet[11] = ipChecksum & 0xFF;
    // 计算前先清零 TCP 校验和
    const tcpStart: number = ipBuffer.length;
    packet[tcpStart + 16] = 0;
    packet[tcpStart + 17] = 0;
    const tcpChecksum: number = PacketUtil.calculateTCPHeaderChecksum(packet, tcpStart,
      tcpBuffer.length + dataLength, ipHeader.destinationIP, ipHeader.sourceIP);
    packet[tcpStart + 16] = (tcpChecksum >>> 8) & 0xFF;
    packet[tcpStart + 17] = tcpChecksum & 0xFF;
    return packet;
  }
}

/**
 * SYN-ACK 构造结果（序列号需要记录到会话）
 */
export class SynAckResult {
  tcpHeader: TCPHeader = new TCPHeader();
  packetData: Uint8Array = new Uint8Array(0);
}

/**
 * UDP 报文解析与构造（移植自 UDPPacketFactory.kt）
 */
export class UDPPacketFactory {
  static createUDPHeader(reader: VpnByteReader): UDPHeader | null {
    if (reader.remaining() < 8) {
      return null;
    }
    const header = new UDPHeader();
    header.sourcePort = reader.readUShort();
    header.destinationPort = reader.readUShort();
    header.length = reader.readUShort();
    header.checksum = reader.readUShort();
    if (header.length < 8 || header.length - 8 > reader.remaining()) return null;
    reader.limitRemaining(header.length - 8);
    return header;
  }

  /**
   * 构造发回 VPN 客户端的 UDP 响应包
   */
  static createResponsePacket(ip: IP4Header, udp: UDPHeader, payload: Uint8Array | null): Uint8Array {
    let udpLen: number = 8;
    if (payload !== null) {
      udpLen += payload.length;
    }
    const ipHeader = ip.copy();
    ipHeader.mayFragment = false;
    ipHeader.sourceIP = ip.destinationIP;
    ipHeader.destinationIP = ip.sourceIP;
    ipHeader.identification = PacketUtil.getPacketId();
    const totalLength: number = ipHeader.getIPHeaderLength() + udpLen;
    ipHeader.totalLength = totalLength;
    const packet: Uint8Array = new Uint8Array(totalLength);
    const ipData: Uint8Array = ipHeader.toBytes();
    ipData[10] = 0;
    ipData[11] = 0;
    const ipChecksum: number = PacketUtil.calculateChecksum(ipData, 0, ipData.length);
    ipData[10] = (ipChecksum >>> 8) & 0xFF;
    ipData[11] = ipChecksum & 0xFF;
    packet.set(ipData, 0);
    let start: number = ipData.length;
    packet[start] = (udp.destinationPort >>> 8) & 0xFF;
    packet[start + 1] = udp.destinationPort & 0xFF;
    start += 2;
    packet[start] = (udp.sourcePort >>> 8) & 0xFF;
    packet[start + 1] = udp.sourcePort & 0xFF;
    start += 2;
    packet[start] = (udpLen >>> 8) & 0xFF;
    packet[start + 1] = udpLen & 0xFF;
    start += 2;
    packet[start] = 0;
    packet[start + 1] = 0; // UDP 校验和为 0（IPv4 下可选）
    start += 2;
    if (payload !== null && payload.length > 0) {
      packet.set(payload, start);
    }
    return packet;
  }

  /**
   * 构造原始 UDP 报头字节（保留源/目的端口原顺序，用于 ICMP 嵌入）
   */
  static toHeaderBytes(udp: UDPHeader): Uint8Array {
    const bytes = new Uint8Array(8);
    bytes[0] = (udp.sourcePort >>> 8) & 0xFF;
    bytes[1] = udp.sourcePort & 0xFF;
    bytes[2] = (udp.destinationPort >>> 8) & 0xFF;
    bytes[3] = udp.destinationPort & 0xFF;
    bytes[4] = (udp.length >>> 8) & 0xFF;
    bytes[5] = udp.length & 0xFF;
    bytes[6] = (udp.checksum >>> 8) & 0xFF;
    bytes[7] = udp.checksum & 0xFF;
    return bytes;
  }
}

/**
 * ICMP 报文构造（用于阻断 QUIC/HTTP3 并诱导应用回退到 TCP）
 */
export class ICMPPacketFactory {
  /**
   * 构造 ICMP Destination Unreachable (type 3, code 3 Port Unreachable) 响应包。
   * 按协议要求携带原始 IP 报头 + 数据报前 8 字节。
   */
  static createPortUnreachable(ip: IP4Header, udp: UDPHeader): Uint8Array {
    const embedded: Uint8Array = new Uint8Array(ip.getIPHeaderLength() + 8);
    embedded.set(ip.toBytes(), 0);
    embedded.set(UDPPacketFactory.toHeaderBytes(udp), ip.getIPHeaderLength());
    const icmpBytes: Uint8Array = new Uint8Array(8 + embedded.length);
    icmpBytes[0] = 3; // type: destination unreachable
    icmpBytes[1] = 3; // code: port unreachable
    icmpBytes[2] = 0;
    icmpBytes[3] = 0;
    icmpBytes[4] = 0;
    icmpBytes[5] = 0;
    icmpBytes[6] = 0;
    icmpBytes[7] = 0;
    icmpBytes.set(embedded, 8);
    const checksum: number = PacketUtil.calculateChecksum(icmpBytes, 0, icmpBytes.length);
    icmpBytes[2] = (checksum >>> 8) & 0xFF;
    icmpBytes[3] = checksum & 0xFF;
    const ipHeader: IP4Header = ip.copy();
    ipHeader.mayFragment = false;
    ipHeader.lastFragment = true;
    ipHeader.fragmentOffset = 0;
    ipHeader.timeToLive = 64;
    ipHeader.protocol = 1; // ICMP
    ipHeader.sourceIP = ip.destinationIP;
    ipHeader.destinationIP = ip.sourceIP;
    ipHeader.identification = PacketUtil.getPacketId();
    const totalLength: number = ipHeader.getIPHeaderLength() + icmpBytes.length;
    ipHeader.totalLength = totalLength;
    const packet: Uint8Array = new Uint8Array(totalLength);
    const ipData: Uint8Array = ipHeader.toBytes();
    ipData[10] = 0;
    ipData[11] = 0;
    const ipChecksum: number = PacketUtil.calculateChecksum(ipData, 0, ipData.length);
    ipData[10] = (ipChecksum >>> 8) & 0xFF;
    ipData[11] = ipChecksum & 0xFF;
    packet.set(ipData, 0);
    packet.set(icmpBytes, ipData.length);
    return packet;
  }

  /**
   * Validate the IPv6 base header and the extension chain this VPN may see.
   * Returns 0 for a packet whose declared chain is inside the payload, 1 for
   * truncation/invalid lengths/excessive chain depth. ESP has no parseable
   * length after its SPI/sequence header, so validation stops there; it is
   * never interpreted as TCP/UDP by the caller.
   */
  static v6ChainStatus(data: Uint8Array): number {
    if (data.length < 40 || (data[0] >>> 4) !== 6) return 1;
    const payloadLength: number = (data[4] << 8) | data[5];
    const payloadEnd: number = 40 + payloadLength;
    if (payloadEnd > data.length) return 1;
    let next: number = data[6];
    let pos: number = 40;
    for (let depth: number = 0; depth <= 16; depth++) {
      if (next === 59 || next === 50) return 0; // no next header / ESP
      if (next === 0 || next === 43 || next === 60 || next === 135 ||
          next === 139 || next === 140) {
        if (pos + 2 > payloadEnd) return 1;
        const length: number = (data[pos + 1] + 1) * 8;
        if (length < 8 || pos + length > payloadEnd) return 1;
        next = data[pos];
        pos += length;
        continue;
      }
      if (next === 44) {
        if (pos + 8 > payloadEnd) return 1;
        const flags: number = (data[pos + 2] << 8) | data[pos + 3];
        if ((flags & 0x0006) !== 0) return 1; // reserved bits must be zero
        next = data[pos];
        pos += 8;
        continue;
      }
      if (next === 51) {
        if (pos + 2 > payloadEnd) return 1;
        const length: number = (data[pos + 1] + 2) * 4;
        if (length < 12 || pos + length > payloadEnd) return 1;
        next = data[pos];
        pos += length;
        continue;
      }
      // No recognizable extension header. Upper-layer protocols (TCP/UDP)
      // and unknown protocols are handled by the VPN's normal policy.
      return 0;
    }
    return 1; // chain too deep / possible loop
  }

  static isV6Fragment(data: Uint8Array): boolean {
    if (data.length < 40 || (data[0] >>> 4) !== 6) return false;
    const end: number = Math.min(data.length, 40 + ((data[4] << 8) | data[5]));
    let next: number = data[6];
    let pos: number = 40;
    for (let depth: number = 0; depth < 16; depth++) {
      if (next === 44) {
        if (pos + 8 > end) return false;
        const flags: number = (data[pos + 2] << 8) | data[pos + 3];
        // Fragment Offset is bits 3..15; M flag is bit 0.
        return (flags & 0x0001) !== 0 || (flags & 0xfff8) !== 0;
      }
      if (next === 0 || next === 43 || next === 60) {
        if (pos + 2 > end) return false;
        const length: number = (data[pos + 1] + 1) * 8;
        if (pos + length > end) return false;
        next = data[pos];
        pos += length;
        continue;
      }
      return false;
    }
    return false;
  }

  /**
   * 构造 ICMPv6 Destination Unreachable (type 1, code 0 No Route) 响应包。
   * 用于接管 IPv6 默认路由后拒绝 v6 连接，诱导应用回退到可捕获的 IPv4。
   */
  static createV6Unreachable(data: Uint8Array): Uint8Array | null {
    if (ICMPPacketFactory.v6ChainStatus(data) !== 0) {
      return null;
    }
    const originalSrc: Uint8Array = data.slice(8, 24);
    const originalDst: Uint8Array = data.slice(24, 40);
    const embedded: Uint8Array = data.slice(0, Math.min(data.length, 1232));
    const icmpBytes: Uint8Array = new Uint8Array(8 + embedded.length);
    icmpBytes[0] = 1; // type: destination unreachable
    icmpBytes[1] = 0; // code: no route to destination
    icmpBytes.set(embedded, 8);
    // ICMPv6 校验和覆盖伪报头：源/目的地址 + 载荷长度 + 下一报头(58)
    const pseudo: Uint8Array = new Uint8Array(40);
    pseudo.set(originalDst, 0);
    pseudo.set(originalSrc, 16);
    pseudo[32] = (icmpBytes.length >>> 24) & 0xFF;
    pseudo[33] = (icmpBytes.length >>> 16) & 0xFF;
    pseudo[34] = (icmpBytes.length >>> 8) & 0xFF;
    pseudo[35] = icmpBytes.length & 0xFF;
    pseudo[39] = 58;
    const sumData: Uint8Array = new Uint8Array(pseudo.length + icmpBytes.length);
    sumData.set(pseudo, 0);
    sumData.set(icmpBytes, pseudo.length);
    const checksum: number = PacketUtil.calculateChecksum(sumData, 0, sumData.length);
    icmpBytes[2] = (checksum >>> 8) & 0xFF;
    icmpBytes[3] = checksum & 0xFF;
    const packet: Uint8Array = new Uint8Array(40 + icmpBytes.length);
    packet[0] = 0x60; // version 6
    packet[4] = (icmpBytes.length >>> 8) & 0xFF;
    packet[5] = icmpBytes.length & 0xFF;
    packet[6] = 58; // next header: ICMPv6
    packet[7] = 64; // hop limit
    packet.set(originalDst, 8);
    packet.set(originalSrc, 24);
    packet.set(icmpBytes, 40);
    return packet;
  }
}
