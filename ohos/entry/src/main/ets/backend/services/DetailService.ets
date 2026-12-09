export interface CaptureDetail {
  requestId: number;
  method: string;
  url: string;
  status: number;
  requestBytes: number;
  responseBytes: number;
  epoch: number;
  sequence: number;
  appliedVersion: number;
}

export interface BodyPage {
  data: string;
  nextOffset: number;
  hasMore: boolean;
}

export interface FramePage {
  frames: string[];
  nextIndex: number;
  hasMore: boolean;
}

export interface ExportResult {
  ok: boolean;
  bytesWritten: number;
  sha256: string;
  error: string;
}

export interface DetailNativePort {
  detail(recordId: number): CaptureDetail | null;
  body(recordId: number, direction: number, offset: number, length: number): BodyPage | null;
  frames(recordId: number, start: number, count: number): FramePage | null;
  exportBody(recordId: number, direction: number, targetPath: string): ExportResult;
  exportHar(targetPath: string): ExportResult;
  release(recordId: number): boolean;
}

export class DetailService {
  static readonly base64Encoding = 'base64';
  static readonly bodyPageBytes: number = 4096;
  static readonly framePageSize: number = 50;
  static readonly headerPageSize: number = 32;
  static readonly maxMessageBytes: number = 4 * 1024 * 1024;

  private readonly port: DetailNativePort;

  constructor(port: DetailNativePort) {
    this.port = port;
  }

  detail(recordId: number): CaptureDetail | null {
    return recordId > 0 ? this.port.detail(recordId) : null;
  }

  body(recordId: number, direction: number, offset: number,
       length: number = DetailService.bodyPageBytes): BodyPage | null {
    if (length <= 0 || length > DetailService.maxMessageBytes) {
      return null;
    }
    return this.port.body(recordId, direction, offset, length);
  }

  frames(recordId: number, start: number,
         count: number = DetailService.framePageSize): FramePage | null {
    if (start < 0 || count <= 0) {
      return null;
    }
    return this.port.frames(recordId, start, count);
  }

  exportBody(recordId: number, direction: number, targetPath: string): ExportResult {
    return this.port.exportBody(recordId, direction, targetPath);
  }

  exportHar(targetPath: string): ExportResult {
    return this.port.exportHar(targetPath);
  }

  release(recordId: number): boolean {
    return this.port.release(recordId);
  }
}