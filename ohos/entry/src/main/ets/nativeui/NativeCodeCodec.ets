export class NativeCodeToken {
  start: number; end: number; color: ResourceColor;
  constructor(start: number, end: number, color: ResourceColor) { this.start = start; this.end = end; this.color = color; }
}
export class NativeCodeCodec {
  static tokens(source: string): NativeCodeToken[] {
    const pattern: RegExp = /\/\*[\s\S]*?\*\/|\/\/[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|\b(?:true|false|null|undefined|const|let|var|function|return|if|else|await|async|throw|new|class|try|catch|for|while)\b|\b\d+(?:\.\d+)?\b/g;
    const result: NativeCodeToken[] = [];
    let match: RegExpExecArray | null = pattern.exec(source);
    while (match !== null && result.length < 4000) {
      const text: string = match[0];
      result.push(new NativeCodeToken(match.index, match.index + text.length,
        text.startsWith('//') || text.startsWith('/*') ? $r('app.color.native_code_comment') :
          ['"', "'", '`'].includes(text[0]) ? $r('app.color.native_code_string') :
            /^\d/.test(text) ? $r('app.color.native_code_number') : $r('app.color.native_code_keyword')));
      match = pattern.exec(source);
    }
    return result;
  }
  static folded(source: string): string {
    // Mask strings/comments using the same lexical tokens, preserving newlines.
    const chars: string[] = source.split('');
    for (const token of NativeCodeCodec.tokens(source)) {
      const first: string = source[token.start];
      if (['"', "'", '`', '/'].includes(first)) {
        for (let i = token.start; i < token.end; i++) if (chars[i] !== '\n') chars[i] = ' ';
      }
    }
    const masked: string[] = chars.join('').split('\n');
    const lines: string[] = source.split('\n');
    const output: string[] = [];
    let depth: number = 0; let hidden: number = 0;
    for (let i = 0; i < lines.length; i++) {
      const before: number = depth;
      for (const c of masked[i]) {
        if (c === '{' || c === '[') depth++;
        if (c === '}' || c === ']') depth = Math.max(0, depth - 1);
      }
      if (before === 0 || depth === 0) {
        if (hidden > 0) { output.push(`    … ${hidden} lines …`); hidden = 0; }
        output.push(lines[i]);
      } else hidden++;
    }
    if (hidden > 0) output.push(`    … ${hidden} lines …`);
    return output.join('\n');
  }
}

