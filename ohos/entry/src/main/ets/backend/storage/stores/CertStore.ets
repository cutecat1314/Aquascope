export interface CertEntry {
  id: string;
  ok: boolean;
  error: string;
  missingCert: boolean;
  missingKey: boolean;
}

export interface CertIndexResult {
  ok: boolean;
  error: string;
  enabled: boolean;
  entries: CertEntry[];
}

const IDENTIFIER_PATTERN: RegExp = /^[A-Za-z0-9._-]{1,64}$/;

export class CertStore {
  static checkIndex(indexJson: string, baseDir: string,
                    exists: (path: string) => boolean): CertIndexResult {
    let source: Record<string, Object>;
    try {
      source = JSON.parse(indexJson) as Record<string, Object>;
    } catch (error) {
      return { ok: false, error: 'parse_error', enabled: false, entries: [] };
    }
    if (!source || typeof source !== 'object' || Array.isArray(source)) {
      return { ok: false, error: 'index_not_object', enabled: false, entries: [] };
    }
    const enabled = source.enabled !== false;
    const list = source.list;
    if (list === undefined) {
      return { ok: true, error: '', enabled, entries: [] };
    }
    if (!Array.isArray(list)) {
      return { ok: false, error: 'index_list_not_array', enabled, entries: [] };
    }

    const entries: CertEntry[] = [];
    for (const raw of list as Object[]) {
      const item = raw as Record<string, Object>;
      const id = typeof item.id === 'string' ? item.id as string : '';
      if (!id) {
        entries.push({ id: '', ok: false, error: 'missing_id', missingCert: false, missingKey: false });
        continue;
      }
      if (!IDENTIFIER_PATTERN.test(id)) {
        entries.push({ id, ok: false, error: 'invalid_id', missingCert: false, missingKey: false });
        continue;
      }
      const certPath = baseDir + '/client_certificates/' + id + '.crt';
      const keyPath = baseDir + '/client_certificates/' + id + '.key';
      const missingCert = !exists(certPath);
      const missingKey = !exists(keyPath);
      let error = '';
      if (missingCert) {
        error = 'missing_cert';
      } else if (missingKey) {
        error = 'missing_key';
      }
      entries.push({
        id,
        ok: !missingCert && !missingKey,
        error,
        missingCert,
        missingKey,
      });
    }
    return { ok: true, error: '', enabled, entries };
  }
}