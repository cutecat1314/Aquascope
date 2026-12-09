export class NativeQrMatrix {
  size: number = 0;
  rows: string[] = [];
}

export class NativeQrCodec {
  static parse(raw: string): NativeQrMatrix {
    if (raw.length > 65536) throw new Error('Invalid QR matrix');
    const matrix = JSON.parse(raw) as NativeQrMatrix;
    if (matrix === null || !Number.isInteger(matrix.size) || matrix.size < 21 || matrix.size > 177 ||
      (matrix.size - 21) % 4 !== 0 || !Array.isArray(matrix.rows) || matrix.rows.length !== matrix.size ||
      matrix.rows.some((row: string) => typeof row !== 'string' || row.length !== matrix.size || !/^[01]+$/.test(row))) {
      throw new Error('Invalid QR matrix');
    }
    return matrix;
  }
}
