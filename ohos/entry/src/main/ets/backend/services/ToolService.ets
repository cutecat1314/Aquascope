export type ToolOperation = 'json.format' | 'json.minify' | 'url.encode' |
  'url.decode' | 'base64.encode' | 'base64.decode' | 'hex.encode' |
  'hex.decode' | 'hash.md5' | 'hash.sha256' | 'time.seconds' |
  'time.milliseconds' | 'time.now';

export interface ToolResult {
  ok: boolean;
  error: string;
  output: string;
}

export const TOOL_INPUT_LIMIT: number = 64 * 1024;
export const TOOL_OUTPUT_LIMIT: number = 512 * 1024;

const OPERATIONS: ToolOperation[] = [
  'json.format', 'json.minify', 'url.encode', 'url.decode',
  'base64.encode', 'base64.decode', 'hex.encode', 'hex.decode',
  'hash.md5', 'hash.sha256', 'time.seconds', 'time.milliseconds', 'time.now',
];

export class ToolService {
  static operations(): ToolOperation[] {
    return OPERATIONS.slice();
  }

  static run(operation: string, input: string, nowMs: number = -1,
             inputLimit: number = TOOL_INPUT_LIMIT,
             outputLimit: number = TOOL_OUTPUT_LIMIT): ToolResult {
    if (ToolService.byteLength(input) > inputLimit) {
      return { ok: false, error: 'tool_input_limit', output: '' };
    }
    let output: string;
    switch (operation) {
      case 'json.format':
        output = JSON.stringify(JSON.parse(input), null, 2);
        break;
      case 'json.minify':
        output = JSON.stringify(JSON.parse(input));
        break;
      case 'url.encode':
        output = encodeURIComponent(input);
        break;
      case 'url.decode':
        output = decodeURIComponent(input);
        break;
      case 'base64.encode':
        output = ToolService.base64Encode(input);
        break;
      case 'base64.decode':
        output = ToolService.base64Decode(input.trim());
        break;
      case 'hex.encode':
        output = ToolService.hexEncode(input);
        break;
      case 'hex.decode':
        output = ToolService.hexDecode(input);
        break;
      case 'time.seconds':
        output = ToolService.timestamp(input, 1000);
        break;
      case 'time.milliseconds':
        output = ToolService.timestamp(input, 1);
        break;
      case 'time.now':
        output = new Date(nowMs >= 0 ? nowMs : Date.now()).toISOString();
        break;
      default:
        return { ok: false, error: 'unknown_tool_operation', output: '' };
    }
    if (ToolService.byteLength(output) > outputLimit) {
      return { ok: false, error: 'tool_output_limit', output: '' };
    }
    return { ok: true, error: '', output: output };
  }

  static byteLength(text: string): number {
    let length = 0;
    for (let index = 0; index < text.length; index++) {
      const code = text.charCodeAt(index);
      if (code < 0x80) {
        length += 1;
      } else if (code < 0x800) {
        length += 2;
      } else if (code >= 0xd800 && code <= 0xdbff) {
        length += 4;
        index += 1;
      } else {
        length += 3;
      }
    }
    return length;
  }

  private static base64Encode(text: string): string {
    const bytes = ToolService.utf8Bytes(text);
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    let output = '';
    for (let index = 0; index < bytes.length; index += 3) {
      const first = bytes[index];
      const second = index + 1 < bytes.length ? bytes[index + 1] : 0;
      const third = index + 2 < bytes.length ? bytes[index + 2] : 0;
      output += alphabet.charAt(first >> 2);
      output += alphabet.charAt(((first & 0x03) << 4) | (second >> 4));
      output += index + 1 < bytes.length
        ? alphabet.charAt(((second & 0x0f) << 2) | (third >> 6)) : '=';
      output += index + 2 < bytes.length ? alphabet.charAt(third & 0x3f) : '=';
    }
    return output;
  }

  private static base64Decode(text: string): string {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    const bytes: number[] = [];
    let buffer = 0;
    let bits = 0;
    for (const ch of text) {
      if (ch === '=' || ch === '\r' || ch === '\n') {
        continue;
      }
      const value = alphabet.indexOf(ch);
      if (value < 0) {
        throw new Error('invalid_base64');
      }
      buffer = (buffer << 6) | value;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        bytes.push((buffer >> bits) & 0xff);
      }
    }
    return ToolService.utf8String(bytes);
  }

  private static hexEncode(text: string): string {
    const parts: string[] = [];
    for (const byte of ToolService.utf8Bytes(text)) {
      parts.push(byte.toString(16).padStart(2, '0'));
    }
    return parts.join(' ');
  }

  private static hexDecode(text: string): string {
    const compact = text.replace(/\s+/g, '');
    if (compact.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(compact)) {
      throw new Error('invalid_hex');
    }
    const bytes: number[] = [];
    for (let index = 0; index < compact.length; index += 2) {
      bytes.push(parseInt(compact.substring(index, index + 2), 16));
    }
    return ToolService.utf8String(bytes);
  }

  private static timestamp(input: string, factor: number): string {
    const value = Number(input.trim());
    if (!Number.isFinite(value) || Math.abs(value) > 8640000000000000 / factor) {
      throw new Error('invalid_timestamp');
    }
    return new Date(value * factor).toISOString();
  }

  private static utf8Bytes(text: string): number[] {
    const bytes: number[] = [];
    for (let index = 0; index < text.length; index++) {
      let code = text.charCodeAt(index);
      if (code < 0x80) {
        bytes.push(code);
      } else if (code < 0x800) {
        bytes.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
      } else if (code >= 0xd800 && code <= 0xdbff && index + 1 < text.length) {
        const low = text.charCodeAt(index + 1);
        const combined = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
        bytes.push(0xf0 | (combined >> 18), 0x80 | ((combined >> 12) & 0x3f),
          0x80 | ((combined >> 6) & 0x3f), 0x80 | (combined & 0x3f));
        index += 1;
      } else {
        bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f),
          0x80 | (code & 0x3f));
      }
    }
    return bytes;
  }

  private static utf8String(bytes: number[]): string {
    let output = '';
    let index = 0;
    while (index < bytes.length) {
      const first = bytes[index];
      if (first < 0x80) {
        output += String.fromCharCode(first);
        index += 1;
      } else if ((first & 0xe0) === 0xc0) {
        output += String.fromCharCode(((first & 0x1f) << 6) | (bytes[index + 1] & 0x3f));
        index += 2;
      } else if ((first & 0xf0) === 0xe0) {
        output += String.fromCharCode(((first & 0x0f) << 12) |
          ((bytes[index + 1] & 0x3f) << 6) | (bytes[index + 2] & 0x3f));
        index += 3;
      } else {
        const code = ((first & 0x07) << 18) | ((bytes[index + 1] & 0x3f) << 12) |
          ((bytes[index + 2] & 0x3f) << 6) | (bytes[index + 3] & 0x3f);
        const adjusted = code - 0x10000;
        output += String.fromCharCode(0xd800 + (adjusted >> 10), 0xdc00 + (adjusted & 0x3ff));
        index += 4;
      }
    }
    return output;
  }
}