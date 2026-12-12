export class VpnHostResult {
  host: string = '';
  incomplete: boolean = false;
}

/** Inspect only the bounded initial HTTP headers or TLS ClientHello. */
export class VpnHost {
  static read(data: Uint8Array): VpnHostResult {
    if (data.length > 0 && data[0] === 0x16) return VpnHost.tls(data);
    const result = new VpnHostResult();
    // HTTP/2 authority is HPACK encoded. Its IP bypass still applies.
    if (data.length >= 3 && data[0] === 80 && data[1] === 82 && data[2] === 73) return result;
    let headers: string = '';
    for (let i: number = 0; i < Math.min(data.length, 65536); i++) headers += String.fromCharCode(data[i]);
    const end: number = headers.indexOf('\r\n\r\n');
    if (end < 0) {
      result.incomplete = data.length < 65536;
      return result;
    }
    const lines: string[] = headers.substring(0, end).split('\r\n');
    for (let i: number = 1; i < lines.length; i++) {
      const colon: number = lines[i].indexOf(':');
      if (colon > 0 && lines[i].substring(0, colon).trim().toLowerCase() === 'host') {
        result.host = VpnHost.normalize(lines[i].substring(colon + 1));
        return result;
      }
    }
    // Absolute-form proxy requests may omit Host (HTTP/1.0).
    const target: string = lines[0].split(' ')[1] ?? '';
    const schemeAt: number = target.indexOf('://');
    if (schemeAt >= 0) result.host = VpnHost.normalize(target.substring(schemeAt + 3).split(/[/?#]/)[0]);
    return result;
  }

  private static normalize(authority: string): string {
    let value: string = authority.trim().toLowerCase();
    if (value.startsWith('[')) {
      const end: number = value.indexOf(']');
      return end > 0 ? value.substring(1, end) : '';
    }
    value = value.split(':')[0];
    return value.endsWith('.') ? value.substring(0, value.length - 1) : value;
  }

  private static tls(data: Uint8Array): VpnHostResult {
    const result = new VpnHostResult();
    const handshake: number[] = [];
    let record: number = 0;
    let required: number = 4;
    // The whole inspected message is bounded to 64 KiB. Record headers and
    // declared lengths are checked before indexing; malformed records return
    // "no host" rather than throwing or treating truncated input as complete.
    while (handshake.length < required && record < 65536) {
      if (record + 5 > data.length) { result.incomplete = true; return result; }
      if (data[record] !== 0x16 || data[record + 1] !== 3) return result;
      const length: number = (data[record + 3] << 8) | data[record + 4];
      if (length === 0 || length > 16384 || record + 5 + length > 65536) {
        return result;
      }
      if (data.length < record + 5 + length) { result.incomplete = true; return result; }
      for (let i: number = record + 5; i < record + 5 + length; i++) handshake.push(data[i]);
      record += 5 + length;
      if (handshake.length >= 4) {
        if (handshake[0] !== 1) return result;
        required = 4 + (handshake[1] << 16) + (handshake[2] << 8) + handshake[3];
        if (required > 65536 || required < 4) return result;
      }
    }
    if (handshake.length < 39 || handshake.length < required) return result;
    const bytes = Uint8Array.from(handshake);
    let pos: number = 38;
    pos += 1 + bytes[pos]; // legacy session ID
    if (pos + 2 > required) return result;
    pos += 2 + VpnHost.u16(bytes, pos); // cipher suites
    if (pos + 1 > required) return result;
    pos += 1 + bytes[pos]; // compression methods
    if (pos + 2 > required) return result;
    const extensionEnd: number = pos + 2 + VpnHost.u16(bytes, pos);
    pos += 2;
    if (extensionEnd > required) return result;
    while (pos + 4 <= extensionEnd) {
      const type: number = VpnHost.u16(bytes, pos);
      const end: number = pos + 4 + VpnHost.u16(bytes, pos + 2);
      pos += 4;
      if (end > extensionEnd) return result;
      if (type === 0) {
        if (pos + 2 > end || pos + 2 + VpnHost.u16(bytes, pos) !== end) return result;
        pos += 2;
        while (pos + 3 <= end) {
          const nameType: number = bytes[pos];
          const nameEnd: number = pos + 3 + VpnHost.u16(bytes, pos + 1);
          pos += 3;
          if (nameEnd > end) return result;
          if (nameType === 0) {
            let name: string = '';
            for (let i: number = pos; i < nameEnd; i++) {
              if (bytes[i] < 33 || bytes[i] > 126) return result;
              name += String.fromCharCode(bytes[i]);
            }
            result.host = VpnHost.normalize(name);
            return result;
          }
          pos = nameEnd;
        }
        return result;
      }
      pos = end;
    }
    return result;
  }

  private static u16(bytes: Uint8Array, pos: number): number {
    return (bytes[pos] << 8) | bytes[pos + 1];
  }
}
