/** System symbol per feature id so no screen depends on font glyph coverage. */
export class NativeUiGlyphs {
  static symbol(id: string): Resource {
    switch (id) {
      case 'capture': return $r('sys.symbol.waveform');
      case 'records': return $r('sys.symbol.magnifyingglass');
      case 'domains': return $r('sys.symbol.compass');
      case 'history': return $r('sys.symbol.clock');
      case 'favorites': return $r('sys.symbol.star');
      case 'paused': return $r('sys.symbol.pause_circle');
      case 'requestActions': return $r('sys.symbol.ellipsis_circle');
      case 'media': return $r('sys.symbol.play');
      case 'block': return $r('sys.symbol.nosign');
      case 'breakpoint': return $r('sys.symbol.pause');
      case 'rewrite': return $r('sys.symbol.square_and_pencil');
      case 'map': return $r('sys.symbol.arrow_left_arrow_right');
      case 'crypto': return $r('sys.symbol.lock');
      case 'scripts': return $r('sys.symbol.character');
      case 'surge': return $r('sys.symbol.wave');
      case 'plugin': return $r('sys.symbol.externaldrive');
      case 'hosts': return $r('sys.symbol.externaldrive');
      case 'environment': return $r('sys.symbol.folder');
      case 'http': return $r('sys.symbol.link');
      case 'websocket': return $r('sys.symbol.wave');
      case 'javascript': return $r('sys.symbol.doc_plaintext');
      case 'replay': return $r('sys.symbol.arrow_counterclockwise');
      case 'qr': return $r('sys.symbol.qrcode');
      case 'xml': return $r('sys.symbol.doc_text');
      case 'compare': return $r('sys.symbol.arrow_left_arrow_right');
      case 'text': return $r('sys.symbol.textformat');
      case 'unicode': return $r('sys.symbol.character');
      case 'aes': return $r('sys.symbol.key');
      case 'regexp': return $r('sys.symbol.list_number');
      case 'certificateHash': return $r('sys.symbol.lock');
      case 'jsonTree': return $r('sys.symbol.rectangle_stack');
      case 'json': return $r('sys.symbol.rectangle_stack');
      case 'url': return $r('sys.symbol.link');
      case 'base64': return $r('sys.symbol.character');
      case 'hex': return $r('sys.symbol.list_number');
      case 'hash': return $r('sys.symbol.lock');
      case 'time': return $r('sys.symbol.clock');
      case 'settings': return $r('sys.symbol.gearshape');
      case 'network': return $r('sys.symbol.wifi');
      case 'preferences': return $r('sys.symbol.paintbrush');
      case 'apps': return $r('sys.symbol.square_grid_2x2');
      case 'certificates': return $r('sys.symbol.lock');
      case 'clientCertificates': return $r('sys.symbol.key');
      case 'weakNetwork': return $r('sys.symbol.wave');
      case 'reports': return $r('sys.symbol.flag');
      case 'mcp': return $r('sys.symbol.externaldrive');
      case 'remote': return $r('sys.symbol.display');
      case 'highlight': return $r('sys.symbol.paintbrush');
      case 'about': return $r('sys.symbol.info_circle');
      default: return $r('sys.symbol.square_grid_2x2');
    }
  }
}
