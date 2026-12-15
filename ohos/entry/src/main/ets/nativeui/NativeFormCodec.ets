import { NativeFormSpec } from './NativeFormTypes';
import { NativeFormSchemas } from './NativeFormSchemas';
export { NativeFormSpec } from './NativeFormTypes';

export class NativeFormCodec {
  static readonly rules: string[] = ['block','breakpoint','rewrite','map','crypto','scripts','hosts','environment','weakNetwork','surge','plugin'];
  static isRule(feature: string): boolean { return NativeFormCodec.rules.includes(feature); }
  static fileFeature(feature: string): boolean {
    return NativeFormCodec.isRule(feature) || ['settings','network','preferences','domains','apps','clientCertificates','reports','remote','highlight','favorites'].includes(feature);
  }
  static specs(feature: string): NativeFormSpec[] { return NativeFormSchemas.specs(feature); }
  static object(raw: string): Record<string, Object> {
    const value = JSON.parse(raw) as Record<string, Object>;
    if (value === null || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid form document');
    return value;
  }
  static read(raw: string, spec: NativeFormSpec): string {
    const value = NativeFormCodec.at(NativeFormCodec.parse(raw,spec.path[0] === 'highlightKeywords'), spec.path.length > 0 ? spec.path : [spec.id]);
    if (spec.kind === 'pairKey') return spec.path[spec.path.length - 1];
    if (value === undefined || value === null) return spec.fallback || (spec.kind === 'bool' ? (['enabled','interceptRequest','interceptResponse'].includes(spec.id) ? 'true' : 'false') : '');
    if (spec.kind === 'lines') {
      if (!Array.isArray(value) || value.some((item: Object) => typeof item !== 'string')) throw new Error('Invalid text list');
      return (value as string[]).join('\n');
    }
    return typeof value === 'string' || typeof value === 'number' || typeof value === 'boolean' ? String(value) : '';
  }
  static write(raw: string, feature: string, id: string, text: string): string {
    const spec = NativeFormCodec.rows(raw, feature).find((item: NativeFormSpec) => item.id === id);
    if (spec === undefined) throw new Error('Unknown form field');
    let value = NativeFormCodec.parse(raw,feature === 'highlight');
    const path = spec.path;
    const before: string = JSON.stringify(NativeFormCodec.at(value, path));
    let changed: Object = text;
    if (spec.kind === 'bool') {
      if (text !== 'true' && text !== 'false') throw new Error('Invalid toggle');
      changed = text === 'true';
    } else if (spec.kind === 'port' || spec.kind === 'optionalPort') {
      if (spec.kind === 'optionalPort' && text === '') {
        return NativeFormCodec.serialize(JSON.parse(NativeFormCodec.remove(value,path)) as Object,raw);
      }
      else {
      if (!/^\d+$/.test(text) || Number(text) < 1 || Number(text) > 65535) throw new Error('Invalid port');
      changed = Number(text);
      }
    } else if (spec.kind === 'number' || spec.kind === 'numericChoice') {
      if (text === '' && before === undefined) return raw;
      const number = Number(text);
      if (text.trim() === '' || !Number.isFinite(number) || number < spec.minimum || number > spec.maximum ||
          (spec.kind === 'number' && path[path.length - 1] !== 'failureRate' && !Number.isInteger(number))) throw new Error('Invalid number');
      changed = number;
    } else if (spec.kind === 'lines') {
      changed = text === '' ? [] : text.split(/\r?\n/).filter((line: string) => line.length > 0);
    } else if (spec.kind === 'pairKey') {
      if (text === '' || ['__proto__','prototype','constructor'].includes(text)) throw new Error('Invalid key');
      const parent = NativeFormCodec.at(value, path.slice(0,-1)) as Record<string,Object>;
      const old = path[path.length-1]; if (old === text) return raw;
      if (Object.keys(parent).includes(text)) throw new Error('Duplicate key');
      const renamed: Record<string,Object> = {};
      for (const key of Object.keys(parent)) renamed[key === old ? text : key] = parent[key];
      if (path.length === 1) value = renamed; else NativeFormCodec.put(value,path.slice(0,-1),renamed);
      return NativeFormCodec.serialize(value,raw);
    }
    else {
      if (['url','urlPattern','host','toAddress'].includes(id) && text.trim().length === 0) throw new Error('Required field');
      if (id === 'accent' && !/^#[0-9a-fA-F]{8}$/.test(text)) throw new Error('Invalid ARGB color');
      changed = text;
    }
    if (before === JSON.stringify(changed)) return raw;
    NativeFormCodec.put(value, path, changed); return NativeFormCodec.serialize(value,raw);
  }
  private static parse(raw: string, decodeHighlight: boolean = false): Object {
    const value = JSON.parse(raw) as Object;
    if (value !== null && typeof value === 'object' && !Array.isArray(value)) {
      const record = value as Record<string,Object>;
      if (decodeHighlight && typeof record['highlightKeywords'] === 'string') record['highlightKeywords'] = JSON.parse(record['highlightKeywords'] as string) as Object;
    }
    return value;
  }
  private static serialize(value: Object, original: string): string {
    const old = JSON.parse(original) as Record<string,Object>;
    if (old !== null && typeof old['highlightKeywords'] === 'string') {
      const record = value as Record<string,Object>;
      if (typeof record['highlightKeywords'] !== 'string') record['highlightKeywords'] = JSON.stringify(record['highlightKeywords']);
    }
    return JSON.stringify(value);
  }
  static at(root: Object, path: string[]): Object | undefined {
    let value: Object = root;
    for (const key of path) {
      if (value === null || typeof value !== 'object') return undefined;
      value = (value as Record<string,Object>)[key];
    }
    return value;
  }
  private static put(root: Object, path: string[], value: Object): void {
    if (path.length === 0) throw new Error('Invalid field path');
    let parent = root as Record<string,Object>;
    for (let index = 0; index < path.length-1; index++) {
      const key = path[index];
      if (['__proto__','prototype','constructor'].includes(key)) throw new Error('Invalid field path');
      if (parent[key] === null || typeof parent[key] !== 'object') parent[key] = {} as Record<string,Object>;
      parent = parent[key] as Record<string,Object>;
    }
    const key = path[path.length-1];
    if (['__proto__','prototype','constructor'].includes(key)) throw new Error('Invalid field path');
    parent[key] = value;
  }
  private static remove(root: Object, path: string[]): string {
    const parent = NativeFormCodec.at(root,path.slice(0,-1)) as Record<string,Object>;
    if (parent === null || parent === undefined) return JSON.stringify(root);
    const next: Record<string,Object> = {};
    for (const key of Object.keys(parent)) if (key !== path[path.length-1]) next[key] = parent[key];
    if (path.length === 1) return JSON.stringify(next);
    NativeFormCodec.put(root,path.slice(0,-1),next); return JSON.stringify(root);
  }
  static rows(raw: string, feature: string): NativeFormSpec[] {
    const data = NativeFormCodec.parse(raw,feature === 'highlight');
    if (data === null || typeof data !== 'object') throw new Error('Invalid form document');
    const out: NativeFormSpec[] = [];
    NativeFormCodec.expand(data, NativeFormCodec.specs(feature), [], 0, out);
    if (out.length > 4096) throw new Error('Form entry limit');
    return out;
  }
  static valid(raw: string, feature: string): boolean {
    if (!['network','settings'].includes(feature)) return true;
    const data = NativeFormCodec.object(raw);
    const proxy = data['externalProxy'] as Record<string,Object>;
    if (proxy === null || proxy === undefined || proxy['enabled'] !== true) return true;
    return typeof proxy['host'] === 'string' && (proxy['host'] as string).trim().length > 0 &&
      typeof proxy['port'] === 'number' && Number.isInteger(proxy['port']) && Number(proxy['port']) > 0 && Number(proxy['port']) <= 65535;
  }
  private static expand(data: Object, specs: NativeFormSpec[], prefix: string[], level: number, out: NativeFormSpec[]): void {
    if (level > 8) throw new Error('Form nesting limit');
    for (const source of specs) {
      const path = source.id === '$root' ? prefix : [...prefix, source.id];
      const spec = new NativeFormSpec(path.length === 1 ? path[0] : JSON.stringify(path), source.title, source.kind, source.choices);
      spec.path = path; spec.level = level; spec.schema = source.schema; spec.fallback = source.fallback;
      spec.minimum = source.minimum; spec.maximum = source.maximum;
      out.push(spec);
      let value = NativeFormCodec.at(data,path);
      if (source.kind === 'group') {
        // Legacy rewrite items stored values directly on the item, not in values.
        const nested = source.id === 'values' && value === undefined ? prefix : path;
        NativeFormCodec.expand(data,NativeFormSchemas.specs(source.schema),nested,level+1,out);
      } else if (source.kind === 'collection' || source.kind === 'pairs') {
        if (value === undefined || value === null) continue;
        if (path.length === 0 && !Array.isArray(value)) {
          if (Object.keys(value).length > 0) throw new Error('Invalid collection');
          continue;
        }
        if (!Array.isArray(value) && (source.kind !== 'pairs' || typeof value !== 'object')) throw new Error('Invalid collection');
        const keys = Object.keys(value);
        for (const key of keys) {
          const entryPath = [...path,key];
          const entry = new NativeFormSpec(JSON.stringify(entryPath)+':entry',source.title,'entry');
          entry.path = entryPath; entry.level = level+1; entry.index = Number(key); entry.schema = source.schema; out.push(entry);
          if (source.kind === 'pairs' && !Array.isArray(value)) {
            const name = new NativeFormSpec(JSON.stringify(entryPath)+':key',NativeFormSchemas.field('name').title,'pairKey');
            name.path=entryPath; name.level=level+2; out.push(name);
            const content = NativeFormCodec.at(data,entryPath);
            const body = new NativeFormSpec(JSON.stringify(entryPath),NativeFormSchemas.field(source.schema === 'keyword' ? 'color' : 'value').title,Array.isArray(content)?'lines':typeof content === 'number'?'number':'multiline');
            if (source.schema === 'keyword') body.maximum = 4294967295;
            body.path=entryPath; body.level=level+2; out.push(body);
          } else NativeFormCodec.expand(data,NativeFormSchemas.specs(source.schema),entryPath,level+2,out);
        }
      }
    }
  }
  static mutate(raw: string, feature: string, id: string, action: string): string {
    const spec = NativeFormCodec.rows(raw,feature).find((row: NativeFormSpec) => row.id === id);
    if (spec === undefined) throw new Error('Unknown collection');
    let data = NativeFormCodec.parse(raw,feature === 'highlight');
    if (action === 'add') {
      let value = NativeFormCodec.at(data,spec.path);
      if (value === undefined || value === null || (spec.path.length === 0 && !Array.isArray(value))) {
        value = spec.kind === 'pairs' ? {} as Record<string,Object> : [] as Object[];
        if (spec.path.length === 0) data = value; else NativeFormCodec.put(data,spec.path,value);
      }
      if (Array.isArray(value)) {
        const item: Record<string,Object> = {};
        for (const field of NativeFormSchemas.specs(spec.schema)) {
          if (field.kind === 'bool') item[field.id] = field.fallback === 'true';
          else if (field.kind === 'collection') item[field.id] = [];
          else if (field.fallback !== '') item[field.id] = ['number','numericChoice'].includes(field.kind) ? Number(field.fallback) : field.fallback;
        }
        value.push(item);
      } else {
        const record = value as Record<string,Object>; const base = spec.schema === 'keyword' ? 'Keyword' : 'Header'; let key = base; let suffix = 1;
        while (Object.keys(record).includes(key)) key = `${base}-${suffix++}`;
        record[key] = spec.schema === 'keyword' ? '#FFFFB300' : '';
      }
    } else {
      const parent = NativeFormCodec.at(data,spec.path.slice(0,-1)); const key = spec.path[spec.path.length-1];
      if (Array.isArray(parent)) {
        const index=Number(key);
        if (action === 'delete') parent.splice(index,1);
        else {
          const other=index+(action==='up'?-1:1);
          if (other < 0 || other >= parent.length) return raw;
          const temp: Object=parent[index] as Object; parent[index]=parent[other]; parent[other]=temp;
        }
      } else if (action === 'delete') return NativeFormCodec.serialize(JSON.parse(NativeFormCodec.remove(data,spec.path)) as Object,raw);
    }
    return NativeFormCodec.serialize(data,raw);
  }
  static title(id: string, fallback: string): ResourceStr {
    switch (id) {
      case 'method': return $r('app.string.native_form_method');
      case 'url': return $r('app.string.native_form_url');
      case 'headers': return $r('app.string.native_form_headers');
      case 'body': return $r('app.string.native_form_body');
      case 'curl': return $r('app.string.native_form_curl');
      case 'source': return $r('app.string.native_form_source');
      case 'input': return $r('app.string.native_form_input');
      case 'document': return $r('app.string.native_form_document');
      case 'enabled': return $r('app.string.native_form_enabled');
      case 'revision': return $r('app.string.native_form_revision');
      case 'rule': return $r('app.string.native_form_rules');
      case 'token': return $r('app.string.native_form_token');
      case 'port': return $r('app.string.native_form_port');
      case 'redactContent': return $r('app.string.native_mcp_redact_content');
      case 'name': return $r('app.string.native_form_name');
      case 'status': return $r('app.string.native_form_status');
      case 'reason': return $r('app.string.native_form_reason');
      case 'bodyKind': return $r('app.string.native_form_body_kind');
      case 'messages': return $r('app.string.native_form_messages');
      case 'right': return $r('app.string.native_form_right');
      case 'pattern': return $r('app.string.native_form_pattern');
      case 'replacement': return $r('app.string.native_form_replacement');
      case 'caseSensitive': return $r('app.string.native_form_case_sensitive');
      case 'key': return $r('app.string.native_fields_key');
      case 'iv': return $r('app.string.native_fields_iv');
      case 'mode': return $r('app.string.native_fields_mode');
      case 'padding': return $r('app.string.native_fields_padding');
      case 'path': return $r('app.string.native_form_path');
      default: return $r('app.string.native_form_unknown_field');
    }
  }
}
