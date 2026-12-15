export interface FeatureInfo {
  name: string;
  route: string;
  testId: string;
}

export interface FeatureLimits {
  fields: number;
  actions: number;
  items: number;
  outputBytes: number;
  tokenChars: number;
}

export interface FeatureValidation {
  ok: boolean;
  error: string;
}

export interface RuleGetResult {
  ok: boolean;
  operation: string;
  seedUrl: string;
  error: string;
}

const FEATURES: FeatureInfo[] = [
  { name: 'http', route: 'editor', testId: 'P5-FEATURE-01' },
  { name: 'websocket', route: 'editor', testId: 'P5-FEATURE-02' },
  { name: 'javascript', route: 'editor', testId: 'P5-FEATURE-03' },
  { name: 'replay', route: 'editor', testId: 'P5-FEATURE-04' },
  { name: 'qr', route: 'editor', testId: 'P5-FEATURE-05' },
  { name: 'xml', route: 'editor', testId: 'P5-FEATURE-06' },
  { name: 'compare', route: 'editor', testId: 'P5-FEATURE-07' },
  { name: 'text', route: 'editor', testId: 'P5-FEATURE-08' },
  { name: 'unicode', route: 'editor', testId: 'P5-FEATURE-09' },
  { name: 'aes', route: 'editor', testId: 'P5-FEATURE-10' },
  { name: 'regexp', route: 'editor', testId: 'P5-FEATURE-11' },
  { name: 'certificateHash', route: 'editor', testId: 'P5-FEATURE-12' },
  { name: 'block', route: 'editor', testId: 'P5-FEATURE-13' },
  { name: 'breakpoint', route: 'editor', testId: 'P5-FEATURE-14' },
  { name: 'crypto', route: 'editor', testId: 'P5-FEATURE-15' },
  { name: 'rewrite', route: 'editor', testId: 'P5-FEATURE-16' },
  { name: 'map', route: 'editor', testId: 'P5-FEATURE-17' },
  { name: 'scripts', route: 'editor', testId: 'P5-FEATURE-18' },
  { name: 'hosts', route: 'editor', testId: 'P5-FEATURE-19' },
  { name: 'environment', route: 'editor', testId: 'P5-FEATURE-20' },
  { name: 'media', route: 'library', testId: 'P5-FEATURE-21' },
  { name: 'features', route: 'library', testId: 'P5-FEATURE-22' },
  { name: 'history', route: 'library', testId: 'P5-FEATURE-23' },
  { name: 'favorites', route: 'library', testId: 'P5-FEATURE-24' },
  { name: 'records', route: 'library', testId: 'P5-FEATURE-25' },
  { name: 'capture', route: 'library', testId: 'P5-FEATURE-26' },
  { name: 'requestActions', route: 'library', testId: 'P5-FEATURE-27' },
  { name: 'paused', route: 'library', testId: 'P5-FEATURE-28' },
  { name: 'remote', route: 'library', testId: 'P5-FEATURE-29' },
  { name: 'highlight', route: 'library', testId: 'P5-FEATURE-30' },
  { name: 'settings', route: 'settings', testId: 'P5-FEATURE-31' },
  { name: 'network', route: 'settings', testId: 'P5-FEATURE-32' },
  { name: 'preferences', route: 'settings', testId: 'P5-FEATURE-33' },
  { name: 'domains', route: 'settings', testId: 'P5-FEATURE-34' },
  { name: 'apps', route: 'settings', testId: 'P5-FEATURE-35' },
  { name: 'certificates', route: 'settings', testId: 'P5-FEATURE-36' },
  { name: 'clientCertificates', route: 'settings', testId: 'P5-FEATURE-37' },
  { name: 'weakNetwork', route: 'settings', testId: 'P5-FEATURE-38' },
  { name: 'reports', route: 'settings', testId: 'P5-FEATURE-39' },
  { name: 'mcp', route: 'settings', testId: 'P5-FEATURE-40' },
  { name: 'about', route: 'settings', testId: 'P5-FEATURE-41' },
  { name: 'jsonTree', route: 'structure', testId: 'P5-FEATURE-42' },
  { name: 'surge', route: 'editor', testId: 'P5-FEATURE-43' },
  { name: 'plugin', route: 'editor', testId: 'P5-FEATURE-44' },
];

const RULE_FEATURES: Set<string> = new Set<string>([
  'block', 'breakpoint', 'crypto', 'rewrite', 'map', 'scripts', 'hosts',
  'environment', 'surge', 'plugin',
]);

export class FeatureRouter {
  static readonly limits: FeatureLimits = {
    fields: 64,
    actions: 20,
    items: 100,
    outputBytes: 512 * 1024,
    tokenChars: 128,
  };

  static features(): FeatureInfo[] {
    return FEATURES.slice();
  }

  static find(name: string): FeatureInfo | null {
    for (const feature of FEATURES) {
      if (feature.name === name) {
        return feature;
      }
    }
    return null;
  }

  static routeFor(name: string): string {
    const feature = FeatureRouter.find(name);
    return feature ? feature.route : '';
  }

  static isRuleFeature(name: string): boolean {
    return RULE_FEATURES.has(name);
  }

  static validate(name: string, fields: number, actions: number, items: number,
                  outputBytes: number, tokenChars: number): FeatureValidation {
    if (!FeatureRouter.find(name)) {
      return { ok: false, error: 'unknown_feature' };
    }
    if (fields > FeatureRouter.limits.fields) {
      return { ok: false, error: 'feature_fields_limit' };
    }
    if (actions > FeatureRouter.limits.actions) {
      return { ok: false, error: 'feature_actions_limit' };
    }
    if (items > FeatureRouter.limits.items) {
      return { ok: false, error: 'feature_items_limit' };
    }
    if (outputBytes > FeatureRouter.limits.outputBytes) {
      return { ok: false, error: 'feature_output_limit' };
    }
    if (tokenChars > FeatureRouter.limits.tokenChars) {
      return { ok: false, error: 'feature_token_limit' };
    }
    return { ok: true, error: '' };
  }

  static prepareRuleGet(name: string, requestUrl: string): RuleGetResult {
    if (!FeatureRouter.isRuleFeature(name)) {
      return { ok: false, operation: '', seedUrl: '', error: 'not_rule_feature' };
    }
    if (requestUrl.length === 0) {
      return { ok: false, operation: '', seedUrl: '', error: 'seed_url_missing' };
    }
    return { ok: true, operation: 'new', seedUrl: requestUrl, error: '' };
  }
}