export class NativeFormLabels {
  static title(id: string): ResourceStr {
    switch (id) {
      case 'highlightEnabled': return $r('app.string.native_highlight_enabled');
      case 'highlightKeywords': return $r('app.string.native_highlight_keywords');
      case 'color': return $r('app.string.native_highlight_color');
      case 'enabled': return $r('app.string.native_fields_enabled');
      case 'name': return $r('app.string.native_fields_name');
      case 'url': return $r('app.string.native_fields_url');
      case 'type': return $r('app.string.native_fields_type');
      case 'item': return $r('app.string.native_fields_item');
      case 'statusCode': return $r('app.string.native_fields_statusCode');
      case 'headers': return $r('app.string.native_fields_headers');
      case 'body': return $r('app.string.native_fields_body');
      case 'bodyType': return $r('app.string.native_fields_bodyType');
      case 'bodyFile': return $r('app.string.native_fields_bodyFile');
      case 'script': return $r('app.string.native_fields_script');
      case 'method': return $r('app.string.native_fields_method');
      case 'items': return $r('app.string.native_fields_items');
      case 'values': return $r('app.string.native_fields_values');
      case 'key': return $r('app.string.native_fields_key');
      case 'value': return $r('app.string.native_fields_value');
      case 'useRegex': return $r('app.string.native_fields_useRegex');
      case 'redirectUrl': return $r('app.string.native_fields_redirectUrl');
      case 'path': return $r('app.string.native_fields_path');
      case 'queryParam': return $r('app.string.native_fields_queryParam');
      case 'urlPattern': return $r('app.string.native_fields_urlPattern');
      case 'field': return $r('app.string.native_fields_field');
      case 'config': return $r('app.string.native_fields_config');
      case 'iv': return $r('app.string.native_fields_iv');
      case 'mode': return $r('app.string.native_fields_mode');
      case 'padding': return $r('app.string.native_fields_padding');
      case 'keyLength': return $r('app.string.native_fields_keyLength');
      case 'ivSource': return $r('app.string.native_fields_ivSource');
      case 'ivPrefixLength': return $r('app.string.native_fields_ivPrefixLength');
      case 'latencyMs': return $r('app.string.native_fields_latencyMs');
      case 'bandwidthKbps': return $r('app.string.native_fields_bandwidthKbps');
      case 'failureRate': return $r('app.string.native_fields_failureRate');
      case 'port': return $r('app.string.native_fields_port');
      case 'enableSsl': return $r('app.string.native_fields_enableSsl');
      case 'enabledHttp2': return $r('app.string.native_fields_enabledHttp2');
      case 'enableSocks5': return $r('app.string.native_fields_enableSocks5');
      case 'startup': return $r('app.string.native_fields_startup');
      case 'proxyPassDomains': return $r('app.string.native_fields_proxyPassDomains');
      case 'historyCacheTime': return $r('app.string.native_fields_historyCacheTime');
      case 'externalProxy': return $r('app.string.native_fields_externalProxy');
      case 'whitelist': return $r('app.string.native_fields_whitelist');
      case 'blacklist': return $r('app.string.native_fields_blacklist');
      case 'capturePacket': return $r('app.string.native_fields_capturePacket');
      case 'host': return $r('app.string.native_fields_host');
      case 'username': return $r('app.string.native_fields_username');
      case 'password': return $r('app.string.native_fields_password');
      case 'list': return $r('app.string.native_fields_list');
      case 'appWhitelistEnabled': return $r('app.string.native_fields_appWhitelistEnabled');
      case 'appWhitelist': return $r('app.string.native_fields_appWhitelist');
      case 'appBlacklist': return $r('app.string.native_fields_appBlacklist');
      case 'theme': return $r('app.string.native_fields_theme');
      case 'locale': return $r('app.string.native_fields_locale');
      case 'accent': return $r('app.string.native_fields_accent');
      case 'clearConfirm': return $r('app.string.native_fields_clearConfirm');
      case 'bottomNavigation': return $r('app.string.native_fields_bottomNavigation');
      case 'variables': return $r('app.string.native_fields_variables');
      case 'urls': return $r('app.string.native_fields_urls');
      case 'id': return $r('app.string.native_fields_id');
      case 'domains': return $r('app.string.native_fields_domains');
      case 'serverUrl': return $r('app.string.native_fields_serverUrl');
      case '$root': return $r('app.string.native_fields_root');
      default: return $r('app.string.native_form_unknown_field');
    }
  }
  static choice(value: string): ResourceStr {
    switch (value) {
      case '': return $r('app.string.native_choice_system');
      case 'local': return $r('app.string.native_options_local');
      case 'script': return $r('app.string.native_options_script');
      case 'requestReplace': return $r('app.string.native_options_requestReplace');
      case 'responseReplace': return $r('app.string.native_options_responseReplace');
      case 'requestUpdate': return $r('app.string.native_options_requestUpdate');
      case 'responseUpdate': return $r('app.string.native_options_responseUpdate');
      case 'redirect': return $r('app.string.native_options_redirect');
      case 'replaceRequestLine': return $r('app.string.native_options_replaceRequestLine');
      case 'replaceRequestHeader': return $r('app.string.native_options_replaceRequestHeader');
      case 'replaceRequestBody': return $r('app.string.native_options_replaceRequestBody');
      case 'replaceResponseStatus': return $r('app.string.native_options_replaceResponseStatus');
      case 'replaceResponseHeader': return $r('app.string.native_options_replaceResponseHeader');
      case 'replaceResponseBody': return $r('app.string.native_options_replaceResponseBody');
      case 'updateBody': return $r('app.string.native_options_updateBody');
      case 'addQueryParam': return $r('app.string.native_options_addQueryParam');
      case 'removeQueryParam': return $r('app.string.native_options_removeQueryParam');
      case 'updateQueryParam': return $r('app.string.native_options_updateQueryParam');
      case 'addHeader': return $r('app.string.native_options_addHeader');
      case 'removeHeader': return $r('app.string.native_options_removeHeader');
      case 'updateHeader': return $r('app.string.native_options_updateHeader');
      case 'text': return $r('app.string.native_options_text');
      case 'base64': return $r('app.string.native_options_base64');
      case 'file': return $r('app.string.native_options_file');
      case 'manual': return $r('app.string.native_options_manual');
      case 'prefix': return $r('app.string.native_options_prefix');
      case 'system': return $r('app.string.native_options_system');
      case 'light': return $r('app.string.native_options_light');
      case 'dark': return $r('app.string.native_options_dark');
      case 'blockRequest': return $r('app.string.native_options_blockRequest');
      case 'blockResponse': return $r('app.string.native_options_blockResponse');
      case 'zh-CN': return $r('app.string.native_options_zh_CN');
      case 'en-US': return $r('app.string.native_options_en_US');
      default: return value;
    }
  }
}
