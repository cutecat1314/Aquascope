export class NativeHttpHeader { name: string = ''; value: string = ''; }
export class NativeHttpResult {
  status: number = 0;
  reason: string = '';
  headers: NativeHttpHeader[] = [];
  body: string = '';
  static parse(raw: string): NativeHttpResult {
    if (raw.length > 524288) throw new Error('HTTP response preview limit');
    const data = JSON.parse(raw) as NativeHttpResult;
    if (data === null || !Number.isInteger(data.status) || data.status < 100 || data.status > 999 ||
      typeof data.reason !== 'string' || typeof data.body !== 'string' || !Array.isArray(data.headers) ||
      data.headers.some((header: NativeHttpHeader) => header === null || typeof header.name !== 'string' || typeof header.value !== 'string')) {
      throw new Error('Invalid HTTP response');
    }
    return data;
  }
}
