import { NativeQrCodec } from './NativeQrCodec';

/** Draw the native encoder's modules; never encode the matrix JSON as QR text. */
@Component
export struct NativeQrPreview {
  @Prop @Watch('redraw') document: string = '';
  @State error: ResourceStr = '';
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(false));
  private canvasReady: boolean = false;

  private redraw(): void {
    if (!this.canvasReady) return;
    const size: number = Math.floor(Math.min(this.context.width, this.context.height));
    if (size <= 0) return;
    // A scanner needs a light quiet zone, so the matrix keeps fixed black on
    // white in every colour mode; the themed card around it supplies the edge.
    this.context.fillStyle = '#FFFFFF';
    this.context.fillRect(0, 0, size, size);
    try {
      const matrix = NativeQrCodec.parse(this.document);
      // Integer module sizes and at least four white modules on every edge.
      const scale: number = Math.max(1, Math.floor(size / (matrix.size + 8)));
      const offset: number = Math.floor((size - matrix.size * scale) / 2);
      this.context.fillStyle = '#000000';
      for (let y: number = 0; y < matrix.size; y++) {
        for (let x: number = 0; x < matrix.size; x++) {
          if (matrix.rows[y][x] === '1') this.context.fillRect(offset + x * scale, offset + y * scale, scale, scale);
        }
      }
      this.error = '';
    } catch (_) { this.error = $r('app.string.native_qr_invalid'); }
  }

  build() {
    Column() {
      Canvas(this.context).width('100%').aspectRatio(1).constraintSize({ maxWidth: 320 })
        .onReady(() => { this.canvasReady = true; this.redraw(); })
        // Single-argument form only: the interval-capped overload needs API 26,
        // above the compatible SDK floor, and redraw is cheap per layout change.
        .onAreaChange(() => { this.redraw(); })
      if (this.error !== '') { Text(this.error).fontColor($r('app.color.native_error')).fontSize(12) }
    }
  }
}
