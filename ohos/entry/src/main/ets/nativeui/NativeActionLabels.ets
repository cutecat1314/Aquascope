import { NativeUiTheme } from './NativeUiTheme';

/**
 * Single canonical map from native backend actions to localized labels.
 * Every action the production editor can emit must appear here so no screen
 * ever renders a raw backend identifier.
 */
export class NativeActionLabels {
  static label(action: string): ResourceStr {
    switch (action) {
      case 'get':
      case 'refresh': return $r('app.string.native_refresh');
      case 'new': return $r('app.string.native_new');
      case 'save':
      case 'save_global':
      case 'save_protection': return $r('app.string.native_save');
      case 'delete':
      case 'remove': return $r('app.string.native_delete');
      case 'up': return $r('app.string.native_move_up');
      case 'down': return $r('app.string.native_move_down');
      case 'import': return $r('app.string.native_form_import');
      case 'export': return $r('app.string.native_form_export');
      case 'run':
      case 'generate':
      case 'apply': return $r('app.string.native_run');
      case 'reset': return $r('app.string.native_form_reset');
      case 'encode': return $r('app.string.native_encode');
      case 'decode': return $r('app.string.native_decode');
      case 'format': return $r('app.string.native_format');
      case 'minify': return $r('app.string.native_minify');
      case 'resume': return $r('app.string.native_resume');
      case 'drop': return $r('app.string.native_action_drop');
      case 'rotate': return $r('app.string.native_action_rotate');
      case 'start': return $r('app.string.native_start_service');
      case 'stop': return $r('app.string.native_stop_service');
      case 'set': return $r('app.string.native_tree_set');
      case 'add': return $r('app.string.native_tree_add');
      case 'add_favorite': return $r('app.string.native_favorite_add');
      case 'pick': return $r('app.string.native_media_pick');
      case 'rename': return $r('app.string.native_tree_rename');
      case 'edit': return $r('app.string.native_edit');
      case 'connect': return $r('app.string.native_connect');
      case 'disconnect': return $r('app.string.native_disconnect');
      case 'send': return $r('app.string.native_send');
      case 'cancel': return $r('app.string.native_cancel_task');
      case 'clear': return $r('app.string.native_clear');
      case 'logs': return $r('app.string.native_script_logs');
      case 'clear_logs': return $r('app.string.native_clear_logs');
      case 'scan':
      case 'scan_image': return $r('app.string.native_scan');
      case 'match': return $r('app.string.native_match');
      case 'compare': return $r('app.string.native_compare');
      case 'replace': return $r('app.string.native_replace');
      case 'encrypt': return $r('app.string.native_encrypt');
      case 'decrypt': return $r('app.string.native_decrypt');
      case 'share': return $r('app.string.native_share');
      default: return $r('app.string.native_action_unknown');
    }
  }
}
