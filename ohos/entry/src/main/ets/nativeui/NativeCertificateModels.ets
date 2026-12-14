import { NativeAdvancedCodec } from './NativeAdvancedModels';
import { NativeUiErrors } from './NativeUiErrors';

export class NativeCertificateInfo {
  subject: string = ''; issuer: string = ''; validFrom: string = ''; validTo: string = ''; sha256: string = '';
  valid: boolean = false; canRestore: boolean = false;
  // Trust is never reported as true: HarmonyOS gives the app no way to read the
  // user trust store, so the page shows an explicit "unverified" state.
  trust: string = 'unverified'; trustDetectable: boolean = false;
}
export class NativeCertificateCodec {
  static readonly fileActions: string[] = ['export_ca'];
  static parse(raw: Object | null): NativeCertificateInfo {
    const state = NativeAdvancedCodec.parse(raw, 'certificates');
    if (state.output.length > 65536) throw new Error('Invalid certificate info');
    const value = JSON.parse(state.output) as NativeCertificateInfo;
    if (value === null || typeof value.subject !== 'string' || typeof value.issuer !== 'string' ||
      typeof value.validFrom !== 'string' || typeof value.validTo !== 'string' || typeof value.sha256 !== 'string' ||
      !/^[0-9a-fA-F]{64}$/.test(value.sha256) || typeof value.valid !== 'boolean' || typeof value.canRestore !== 'boolean') {
      throw new Error('Invalid certificate info');
    }
    if (value.trust !== undefined && typeof value.trust !== 'string') throw new Error('Invalid certificate info');
    if (value.trustDetectable !== undefined && typeof value.trustDetectable !== 'boolean') throw new Error('Invalid certificate info');
    return value;
  }
  static title(action: string): Resource {
    switch (action) {
      case 'generate_ca': return $r('app.string.native_ca_generate');
      case 'restore_ca': return $r('app.string.native_ca_restore');
      default: return $r('app.string.native_ca_export_ca');
    }
  }
  static error(message: string): ResourceStr {
    if (message === 'ca_certificate_required') return $r('app.string.native_ca_not_ca');
    if (message === 'ca_certificate_expired_or_not_yet_valid') return $r('app.string.native_ca_expired');
    return NativeUiErrors.message(message);
  }
}
