/**
 * P2 config field schema: the single source of truth for the high-frequency
 * settings pages. A field is data, not UI code: the form renderer walks
 * CONFIG_SCHEMA and validates every edit with validateConfigValue, so a new
 * setting is added here (canonical tree) and mirrored into the entry tree by
 * tool/check_mihomo_entry.py — never hardcoded twice.
 *
 * `apply` answers "how does this field reach the kernel":
 *   - patch:  one field edit becomes a PATCH /configs body (hub/route/configs.go
 *             configSchema supports mode, mixed-port, allow-lan, ipv6,
 *             log-level, tun.{enable,stack,mtu});
 *   - reload: the kernel's PATCH schema does not accept it (dns is absent from
 *             configSchema), so the form must go through the whole-YAML reload
 *             path that P2 adds later. Until then the renderer keeps it read-only.
 *
 * Versioning: bump `version` when a field's meaning, range or default changes;
 * a form that cached an older version must re-read the schema.
 */

export type ConfigFieldType = 'number' | 'boolean' | 'enum' | 'string';

export interface ConfigField {
  /** Dotted kernel key, e.g. 'tun.mtu'. */
  key: string;
  /** Chinese label shown in forms. */
  title: string;
  type: ConfigFieldType;
  /** Serialized default; always validated by validateConfigValue. */
  defaultValue: string;
  /** Allowed values for enum fields; empty for every other type. */
  options: string[];
  /** Inclusive bounds for number fields; ignored by other types. */
  min: number;
  max: number;
  /** Regular expression for string fields; empty means any text. */
  pattern: string;
  /** String fields: an empty value is rejected when true. */
  required: boolean;
  /** 'patch' = PATCH /configs carries it; 'reload' = needs a whole-config reload. */
  apply: string;
  /** Schema version of this field definition. */
  version: number;
}

export interface ConfigValidation {
  ok: boolean;
  /** Normalized value when ok, otherwise the raw input. */
  value: string;
  /** Human-readable rejection reason; empty when ok. */
  reason: string;
}

function isDigits(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 0x30 || code > 0x39) { return false; }
  }
  return true;
}

function isIntegerText(text: string): boolean {
  const trimmed: string = text.trim();
  if (trimmed.length === 0) { return false; }
  const first: string = trimmed.charAt(0);
  if (first === '-' || first === '+') {
    if (trimmed.length === 1) { return false; }
    return isDigits(trimmed.substring(1));
  }
  return isDigits(trimmed);
}

export const CONFIG_SCHEMA: ConfigField[] = [
  {
    key: 'mode', title: '代理模式', type: 'enum', defaultValue: 'rule',
    options: ['rule', 'global', 'direct'], min: 0, max: 0, pattern: '', required: true,
    apply: 'patch', version: 1
  },
  {
    key: 'mixed-port', title: '混合端口', type: 'number', defaultValue: '7890',
    options: [], min: 0, max: 65535, pattern: '', required: true,
    apply: 'patch', version: 1
  },
  {
    key: 'allow-lan', title: '允许局域网连接', type: 'boolean', defaultValue: 'false',
    options: [], min: 0, max: 0, pattern: '', required: true,
    apply: 'patch', version: 1
  },
  {
    key: 'ipv6', title: 'IPv6', type: 'boolean', defaultValue: 'false',
    options: [], min: 0, max: 0, pattern: '', required: true,
    apply: 'patch', version: 1
  },
  {
    key: 'log-level', title: '日志级别', type: 'enum', defaultValue: 'info',
    options: ['silent', 'error', 'warning', 'info', 'debug'], min: 0, max: 0, pattern: '',
    required: true, apply: 'patch', version: 1
  },
  {
    key: 'tun.enable', title: 'TUN 接管', type: 'boolean', defaultValue: 'true',
    options: [], min: 0, max: 0, pattern: '', required: true,
    apply: 'patch', version: 1
  },
  {
    key: 'tun.stack', title: 'TUN 栈', type: 'enum', defaultValue: 'gvisor',
    options: ['gvisor', 'system', 'mixed'], min: 0, max: 0, pattern: '', required: true,
    apply: 'patch', version: 1
  },
  {
    key: 'tun.mtu', title: 'TUN MTU', type: 'number', defaultValue: '1400',
    options: [], min: 576, max: 1500, pattern: '', required: true,
    apply: 'patch', version: 1
  },
  {
    key: 'dns.nameserver', title: 'DNS 服务器', type: 'string', defaultValue: '223.5.5.5',
    options: [], min: 0, max: 0, pattern: '^[0-9A-Za-z.:\\[\\] ,]+$', required: true,
    apply: 'reload', version: 1
  }
];

export function findConfigField(key: string): ConfigField | null {
  for (let i = 0; i < CONFIG_SCHEMA.length; i++) {
    if (CONFIG_SCHEMA[i].key === key) { return CONFIG_SCHEMA[i]; }
  }
  return null;
}

/** Validates one raw string against a field; the renderer calls this before PATCH. */
export function validateConfigValue(field: ConfigField, raw: string): ConfigValidation {
  if (field.type === 'boolean') {
    const text: string = raw.trim().toLowerCase();
    if (text === 'true' || text === 'false') {
      return { ok: true, value: text, reason: '' };
    }
    return { ok: false, value: raw, reason: `${field.title}只能是 true 或 false` };
  }
  if (field.type === 'enum') {
    const text: string = raw.trim();
    for (let i = 0; i < field.options.length; i++) {
      if (field.options[i] === text) { return { ok: true, value: text, reason: '' }; }
    }
    return { ok: false, value: raw, reason: `${field.title}只能是：${field.options.join('、')}` };
  }
  if (field.type === 'number') {
    if (!isIntegerText(raw)) {
      return { ok: false, value: raw, reason: `${field.title}必须是整数` };
    }
    const value: number = parseInt(raw, 10);
    if (!Number.isNaN(value) && value >= field.min && value <= field.max) {
      return { ok: true, value: String(value), reason: '' };
    }
    return {
      ok: false, value: raw,
      reason: `${field.title}必须在 ${field.min} 到 ${field.max} 之间`
    };
  }
  const text: string = raw.trim();
  if (field.required && text.length === 0) {
    return { ok: false, value: raw, reason: `${field.title}不能为空` };
  }
  if (field.pattern.length > 0 && text.length > 0 && !new RegExp(field.pattern).test(text)) {
    return { ok: false, value: raw, reason: `${field.title}格式不正确` };
  }
  return { ok: true, value: text, reason: '' };
}

/** Validates by key; unknown keys are rejected so a typo cannot silently no-op. */
export function validateConfigField(key: string, raw: string): ConfigValidation {
  const field: ConfigField | null = findConfigField(key);
  if (field === null) {
    return { ok: false, value: raw, reason: `未知配置项：${key}` };
  }
  return validateConfigValue(field, raw);
}
