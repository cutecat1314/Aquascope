export class NativeEditorField {
  id: string = '';
  label: string = '';
  value: string = '';
  kind: string = 'text';
  choices: string[] = [];
  choiceLabels: string[] = [];
}
export class NativeEditorItem {
  id: string = '';
  title: string = '';
  detail: string = '';
  enabled: boolean = true;
}
export class NativeEditorResult {
  version: number = 1;
  feature: string = '';
  fields: NativeEditorField[] = [];
  actions: string[] = [];
  items: NativeEditorItem[] = [];
  output: string = '';
  token: string = '';
  target: string = '';
  route: string = '';
  routeTarget: string = '';
  selected: number = -1;
  offset: number = 0;
  total: number = 0;
  connected: boolean = false;

  /**
   * Reassignable copy for @State. Screens edit field objects in place and only
   * need a new top-level identity for ArkUI, so the decoded arrays stay shared;
   * the previous JSON round-trip copied the whole payload on every keystroke.
   *
   * Contract: the result owns its scalar fields, while `fields`, `actions` and
   * `items` are shared with `source` and are read-only for the caller. Edit
   * `fields[].value` in place and reassign a fresh snapshot to `data`; never
   * retain a snapshot across a re-parse and never push/splice/replace those
   * arrays. `test/ohos_native_page_behavior_test.cjs` pins this behaviour, so a
   * switch to deep copies has to update that test deliberately.
   */
  static snapshot(source: NativeEditorResult): NativeEditorResult {
    const data = new NativeEditorResult();
    data.version = source.version; data.feature = source.feature;
    data.fields = source.fields; data.actions = source.actions;
    data.items = source.items; data.output = source.output;
    data.token = source.token; data.target = source.target;
    data.route = source.route; data.routeTarget = source.routeTarget;
    data.selected = source.selected; data.offset = source.offset;
    data.total = source.total; data.connected = source.connected;
    return data;
  }
}
export class NativeEditorQuery {
  feature: string;
  action: string;
  fields: NativeEditorField[] = [];
  selected: number = -1;
  token: string = '';
  target: string = '';
  route: string = '';
  routeTarget: string = '';
  offset: number = 0;
  item: string = '';
  field: string = '';
  requestId: string = '';
  constructor(feature: string, action: string) { this.feature = feature; this.action = action; }
}
export class NativeAdvancedCodec {
  static readonly features: string[] = ['http', 'websocket', 'javascript', 'replay', 'xml', 'compare', 'text',
    'unicode', 'aes', 'qr', 'regexp', 'certificateHash', 'block', 'rewrite', 'map', 'crypto', 'scripts',
    'breakpoint', 'hosts', 'environment', 'surge', 'plugin', 'settings', 'network', 'preferences', 'domains', 'apps', 'certificates',
    'clientCertificates', 'weakNetwork', 'reports', 'mcp', 'about', 'features', 'history', 'favorites', 'records',
    'capture', 'requestActions', 'paused', 'remote', 'highlight', 'jsonTree', 'media'];
  private static text(value: string, max: number): boolean { return typeof value === 'string' && value.length <= max; }
  static parse(raw: Object | null, feature: string): NativeEditorResult {
    if (typeof raw !== 'string' || raw.length > 4 * 1024 * 1024) throw new Error('Invalid editor payload');
    const data = JSON.parse(raw) as NativeEditorResult;
    if (data.version !== 1 || data.feature !== feature || !NativeAdvancedCodec.features.includes(feature) ||
      !Array.isArray(data.fields) || data.fields.length > 64 || !Array.isArray(data.actions) || data.actions.length > 20 ||
      !Array.isArray(data.items) || data.items.length > 100 || !NativeAdvancedCodec.text(data.output, 512 * 1024) ||
      !NativeAdvancedCodec.text(data.token, 128) || !Number.isInteger(data.selected) || data.selected < -1 ||
      !Number.isSafeInteger(data.offset) || data.offset < 0 || !Number.isSafeInteger(data.total) || data.total < 0 ||
      data.offset > data.total || (data.selected >= 0 && data.selected >= data.total) || typeof data.connected !== 'boolean') throw new Error('Invalid editor state');
    data.target = data.target ?? ''; data.route = data.route ?? ''; data.routeTarget = data.routeTarget ?? '';
    if (!NativeAdvancedCodec.text(data.target, 128) || !NativeAdvancedCodec.text(data.routeTarget, 128) ||
      (data.route.length > 0 && data.route !== 'detail' && !NativeAdvancedCodec.features.includes(data.route))) throw new Error('Invalid native route');
    const ids: Set<string> = new Set();
    for (const field of data.fields) {
      if (!NativeAdvancedCodec.text(field.id, 64) || field.id.length === 0 || ids.has(field.id) ||
        !NativeAdvancedCodec.text(field.label, 128) || !NativeAdvancedCodec.text(field.value, 512 * 1024) ||
        !['text', 'code', 'json', 'secret', 'bool', 'choice', 'path'].includes(field.kind) ||
        !Array.isArray(field.choices) || field.choices.length > 512 || !Array.isArray(field.choiceLabels) ||
        (field.choiceLabels.length !== 0 && field.choiceLabels.length !== field.choices.length)) throw new Error('Invalid editor field');
      ids.add(field.id);
      for (const choice of field.choices) if (!NativeAdvancedCodec.text(choice, 256)) throw new Error('Invalid editor choice');
      for (const label of field.choiceLabels) if (!NativeAdvancedCodec.text(label, 513)) throw new Error('Invalid editor label');
      if (field.kind === 'bool' && field.value !== 'true' && field.value !== 'false') throw new Error('Invalid toggle');
    }
    const items: Set<string> = new Set();
    for (const item of data.items) {
      if (!NativeAdvancedCodec.text(item.id, 128) || item.id.length === 0 || items.has(item.id) || !NativeAdvancedCodec.text(item.title, 8192) ||
        !NativeAdvancedCodec.text(item.detail, 8192) || typeof item.enabled !== 'boolean') throw new Error('Invalid editor item');
      items.add(item.id);
    }
    for (const action of data.actions) if (!NativeAdvancedCodec.text(action, 64)) throw new Error('Invalid editor action');
    return data;
  }
}
