/**
 * Single canonical map from native error codes to localized messages.
 * Every code in contracts/errors.json must appear here so no screen renders a
 * raw backend identifier. Unknown text falls back to the original message so
 * internal validation failures stay diagnosable.
 */
export class NativeUiErrors {
  private static lookup(code: string): Resource | undefined {
    switch (code) {
      case 'action_unavailable': return $r('app.string.native_error_action_unavailable');
      case 'body_store_unavailable': return $r('app.string.native_error_body_store_unavailable');
      case 'clear_unavailable': return $r('app.string.native_error_clear_unavailable');
      case 'context_unavailable': return $r('app.string.native_error_context_unavailable');
      case 'favorite_unavailable': return $r('app.string.native_error_favorite_unavailable');
      case 'history_unavailable': return $r('app.string.native_error_history_unavailable');
      case 'index_unavailable': return $r('app.string.native_error_index_unavailable');
      case 'replay_unavailable': return $r('app.string.native_error_replay_unavailable');
      case 'route_unavailable': return $r('app.string.native_error_route_unavailable');
      case 'rule_service_unavailable': return $r('app.string.native_error_rule_service_unavailable');
      case 'services_unavailable': return $r('app.string.native_error_services_unavailable');
      case 'spool_directory_unavailable': return $r('app.string.native_error_spool_directory_unavailable');
      case 'abi_retired': return $r('app.string.native_error_abi_retired');
      case 'batch_too_large': return $r('app.string.native_error_batch_too_large');
      case 'ca_backup_missing': return $r('app.string.native_error_ca_backup_missing');
      case 'ca_certificate_expired_or_not_yet_valid': return $r('app.string.native_error_ca_certificate_expired_or_not_yet_valid');
      case 'ca_certificate_required': return $r('app.string.native_error_ca_certificate_required');
      case 'ca_export_write_failed': return $r('app.string.native_error_ca_export_write_failed');
      case 'ca_generation_failed': return $r('app.string.native_error_ca_generation_failed');
      case 'breakpoint_expired': return $r('app.string.native_error_breakpoint_expired');
      case 'busy': return $r('app.string.native_error_busy');
      case 'capture_busy': return $r('app.string.native_error_capture_busy');
      case 'capture_rejected': return $r('app.string.native_error_capture_rejected');
      case 'certificate_file_service_unavailable': return $r('app.string.native_error_certificate_file_service_unavailable');
      case 'chunk_limit': return $r('app.string.native_error_chunk_limit');
      case 'client_certificate_expired': return $r('app.string.native_error_client_certificate_expired');
      case 'config_busy': return $r('app.string.native_error_config_busy');
      case 'config_unavailable': return $r('app.string.native_error_config_unavailable');
      case 'config_write_failed': return $r('app.string.native_error_config_write_failed');
      case 'configuration_file_service_unavailable': return $r('app.string.native_error_configuration_file_service_unavailable');
      case 'copy_limit': return $r('app.string.native_error_copy_limit');
      case 'decoded_preview_limit': return $r('app.string.native_error_decoded_preview_limit');
      case 'disk_error': return $r('app.string.native_error_disk_error');
      case 'draining': return $r('app.string.native_error_draining');
      case 'editor_busy': return $r('app.string.native_error_editor_busy');
      case 'editor_closed': return $r('app.string.native_error_editor_closed');
      case 'editor_file_limit': return $r('app.string.native_error_editor_file_limit');
      case 'editor_operation_failed': return $r('app.string.native_error_editor_operation_failed');
      case 'editor_output_limit': return $r('app.string.native_error_editor_output_limit');
      case 'editor_unavailable': return $r('app.string.native_error_editor_unavailable');
      case 'export_unavailable': return $r('app.string.native_error_export_unavailable');
      case 'favorite_expired': return $r('app.string.native_error_favorite_expired');
      case 'favorite_save_failed': return $r('app.string.native_error_favorite_save_failed');
      case 'feature_unavailable': return $r('app.string.native_error_feature_unavailable');
      case 'frame_expired': return $r('app.string.native_error_frame_expired');
      case 'history_expired': return $r('app.string.native_error_history_expired');
      case 'history_file_service_unavailable': return $r('app.string.native_error_history_file_service_unavailable');
      case 'invalid_argument': return $r('app.string.native_error_invalid_argument');
      case 'invalid_body_mode': return $r('app.string.native_error_invalid_body_mode');
      case 'invalid_boolean_result': return $r('app.string.native_error_invalid_boolean_result');
      case 'invalid_capture_state': return $r('app.string.native_error_invalid_capture_state');
      case 'invalid_config_arguments': return $r('app.string.native_error_invalid_config_arguments');
      case 'invalid_detail_arguments': return $r('app.string.native_error_invalid_detail_arguments');
      case 'invalid_detail_side': return $r('app.string.native_error_invalid_detail_side');
      case 'invalid_editor_arguments': return $r('app.string.native_error_invalid_editor_arguments');
      case 'invalid_editor_field': return $r('app.string.native_error_invalid_editor_field');
      case 'invalid_editor_fields': return $r('app.string.native_error_invalid_editor_fields');
      case 'invalid_file_field': return $r('app.string.native_error_invalid_file_field');
      case 'invalid_image': return $r('app.string.native_error_invalid_image');
      case 'invalid_limit': return $r('app.string.native_error_invalid_limit');
      case 'invalid_media_action': return $r('app.string.native_error_invalid_media_action');
      case 'invalid_request_id': return $r('app.string.native_error_invalid_request_id');
      case 'invalid_section': return $r('app.string.native_error_invalid_section');
      case 'invalid_structure_arguments': return $r('app.string.native_error_invalid_structure_arguments');
      case 'invalid_tool_arguments': return $r('app.string.native_error_invalid_tool_arguments');
      case 'javascript_busy': return $r('app.string.native_error_javascript_busy');
      case 'javascript_error': return $r('app.string.native_error_javascript_error');
      case 'javascript_timeout': return $r('app.string.native_error_javascript_timeout');
      case 'javascript_worker_failed': return $r('app.string.native_error_javascript_worker_failed');
      case 'json_depth_limit': return $r('app.string.native_error_json_depth_limit');
      case 'json_preview_limit': return $r('app.string.native_error_json_preview_limit');
      case 'json_tree_limit': return $r('app.string.native_error_json_tree_limit');
      case 'library_busy': return $r('app.string.native_error_library_busy');
      case 'media_file_service_unavailable': return $r('app.string.native_error_media_file_service_unavailable');
      case 'media_file_too_large': return $r('app.string.native_error_media_file_too_large');
      case 'media_file_unavailable': return $r('app.string.native_error_media_file_unavailable');
      case 'media_type_unsupported': return $r('app.string.native_error_media_type_unsupported');
      case 'message_expired': return $r('app.string.native_error_message_expired');
      // N-API boundary codes produced by NativeCore.ets are not in the C++
      // error contract, but they still must not reach a screen as raw text.
      case 'native_dispatch_failed': return $r('app.string.native_error_native_dispatch_failed');
      case 'native_initialization_failed': return $r('app.string.native_error_native_initialization_failed');
      case 'native_not_initialized': return $r('app.string.native_error_native_not_initialized');
      case 'native_not_ready': return $r('app.string.native_error_native_not_ready');
      case 'native_route_required': return $r('app.string.native_error_native_route_required');
      case 'native_ui_disposed': return $r('app.string.native_error_native_ui_disposed');
      case 'native_ui_failed': return $r('app.string.native_error_native_ui_failed');
      // Platform capability codes produced by the ArkTS layer. They are not in
      // the C++ error contract, but a missing system capability must still be
      // explained instead of surfacing a raw code or a silent timeout.
      case 'background_unavailable': return $r('app.string.native_error_background_unavailable');
      case 'scan_unavailable': return $r('app.string.native_error_scan_unavailable');
      case 'share_unavailable': return $r('app.string.native_error_share_unavailable');
      case 'vpn_extension_unavailable': return $r('app.string.native_error_vpn_extension_unavailable');
      case 'vpn_start_timeout': return $r('app.string.native_error_vpn_start_timeout');
      // Platform command codes returned by the native backend. A backgrounded
      // app can miss the receipt, so the state must be re-read before any retry.
      case 'platform_state_unconfirmed': return $r('app.string.native_error_platform_state_unconfirmed');
      case 'platform_operation_busy': return $r('app.string.native_error_platform_operation_busy');
      case 'runtime_closed': return $r('app.string.native_error_runtime_closed');
      case 'navigation_busy': return $r('app.string.native_error_navigation_busy');
      case 'no_response': return $r('app.string.native_error_no_response');
      case 'not_implemented': return $r('app.string.native_error_not_implemented');
      case 'not_media': return $r('app.string.native_error_not_media');
      case 'operation_cancelled': return $r('app.string.native_error_operation_cancelled');
      case 'picker_already_active': return $r('app.string.native_error_picker_already_active');
      case 'port_in_use': return $r('app.string.native_error_port_in_use');
      case 'qr_input_limit': return $r('app.string.native_error_qr_input_limit');
      case 'remote_source_insecure': return $r('app.string.native_error_remote_source_insecure');
      case 'remote_source_limit': return $r('app.string.native_error_remote_source_limit');
      case 'remote_source_unavailable': return $r('app.string.native_error_remote_source_unavailable');
      case 'replay_expired': return $r('app.string.native_error_replay_expired');
      case 'request_expired': return $r('app.string.native_error_request_expired');
      case 'rollback_failed': return $r('app.string.native_error_rollback_failed');
      case 'rule_changed': return $r('app.string.native_error_rule_changed');
      case 'rule_expired': return $r('app.string.native_error_rule_expired');
      case 'rule_not_found': return $r('app.string.native_error_rule_not_found');
      case 'rule_size_limit': return $r('app.string.native_error_rule_size_limit');
      case 'rules_busy': return $r('app.string.native_error_rules_busy');
      case 'rules_changed': return $r('app.string.native_error_rules_changed');
      case 'session_expired': return $r('app.string.native_error_session_expired');
      case 'settings_busy': return $r('app.string.native_error_settings_busy');
      case 'stale_handle': return $r('app.string.native_error_stale_handle');
      case 'tls_certificate_expired': return $r('app.string.native_error_tls_certificate_expired');
      case 'tls_certificate_invalid': return $r('app.string.native_error_tls_certificate_invalid');
      case 'tls_handshake_failed': return $r('app.string.native_error_tls_handshake_failed');
      case 'tls_hostname_mismatch': return $r('app.string.native_error_tls_hostname_mismatch');
      case 'tls_init_failed': return $r('app.string.native_error_tls_init_failed');
      case 'tls_untrusted_chain': return $r('app.string.native_error_tls_untrusted_chain');
      case 'tool_input_limit': return $r('app.string.native_error_tool_input_limit');
      case 'tool_output_limit': return $r('app.string.native_error_tool_output_limit');
      case 'unknown_config': return $r('app.string.native_error_unknown_config');
      case 'unknown_editor': return $r('app.string.native_error_unknown_editor');
      case 'unknown_editor_action': return $r('app.string.native_error_unknown_editor_action');
      case 'unknown_library_action': return $r('app.string.native_error_unknown_library_action');
      case 'unknown_media_action': return $r('app.string.native_error_unknown_media_action');
      case 'unknown_native_feature': return $r('app.string.native_error_unknown_native_feature');
      case 'unknown_native_library': return $r('app.string.native_error_unknown_native_library');
      case 'unknown_native_settings': return $r('app.string.native_error_unknown_native_settings');
      case 'unknown_remote_action': return $r('app.string.native_error_unknown_remote_action');
      case 'unknown_rule_action': return $r('app.string.native_error_unknown_rule_action');
      case 'unknown_rule_field': return $r('app.string.native_error_unknown_rule_field');
      case 'unknown_rules': return $r('app.string.native_error_unknown_rules');
      case 'unknown_settings_action': return $r('app.string.native_error_unknown_settings_action');
      case 'unknown_tool_operation': return $r('app.string.native_error_unknown_tool_operation');
      case 'unsupported_preview_encoding': return $r('app.string.native_error_unsupported_preview_encoding');
      case 'vpn_authorization_denied': return $r('app.string.native_error_vpn_authorization_denied');
      case 'vpn_start_failed': return $r('app.string.native_error_vpn_start_failed');
      case 'vpn_stop_failed': return $r('app.string.native_error_vpn_stop_failed');
      case 'websocket_not_connected': return $r('app.string.native_error_websocket_not_connected');
      default: return undefined;
    }
  }

  /** Localized message for a native error code or a raw backend string. */
  static message(code: string): ResourceStr {
    if (code.length === 0) return '';
    const exact = NativeUiErrors.lookup(code);
    if (exact !== undefined) return exact;
    const cut = code.indexOf(':');
    if (cut > 0) {
      const partial = NativeUiErrors.lookup(code.substring(0, cut).trim());
      if (partial !== undefined) return partial;
    }
    return code;
  }

  /** Localized text for a state that may already hold a resource. */
  static resolve(value: ResourceStr): ResourceStr {
    return typeof value === 'string' ? NativeUiErrors.message(value) : value;
  }
}
