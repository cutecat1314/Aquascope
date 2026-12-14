import { NativeEditorResult } from './NativeAdvancedModels';

/**
 * Form screen state helpers.
 *
 * Kept outside NativeAdvancedModels.ets because that catalog file is hashed by
 * the frozen contracts; a UI-only copy must not change the contract fingerprint.
 */
export class NativeEditorState {
  /**
   * New state identity for a form screen without serializing the document.
   * Field objects are already edited in place, and the other arrays are only
   * replaced by a native response, so a JSON round-trip per keystroke (which
   * copies up to the 512 KiB field limit) buys nothing.
   */
  static copy(data: NativeEditorResult): NativeEditorResult {
    const next = new NativeEditorResult();
    next.version = data.version; next.feature = data.feature;
    next.fields = data.fields; next.actions = data.actions;
    next.items = data.items; next.output = data.output;
    next.token = data.token; next.target = data.target;
    next.route = data.route; next.routeTarget = data.routeTarget;
    next.selected = data.selected; next.offset = data.offset;
    next.total = data.total; next.connected = data.connected;
    return next;
  }
}
