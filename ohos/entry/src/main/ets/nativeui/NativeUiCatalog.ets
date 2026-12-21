/** Presentation metadata only; feature IDs follow the frozen native contract. */
export class NativeFeatureLink {
  id: string; group: string; title: Resource; hint: Resource; keywords: string;
  /**
   * Hidden entries stay in the catalog so the frozen 44-feature contract and
   * its localized titles keep working, but no list or route offers them. A2
   * decision: the mihomo data plane has no equivalent for these rule families,
   * so their entry points are hidden instead of offering a switch that cannot
   * take effect.
   */
  hidden: boolean;
  constructor(id: string, group: string, title: Resource, hint: Resource, keywords: string,
    hidden: boolean = false) {
    this.id = id; this.group = group; this.title = title; this.hint = hint; this.keywords = keywords;
    this.hidden = hidden;
  }
}

export class NativeUiCatalog {
  static readonly features: NativeFeatureLink[] = [
    new NativeFeatureLink('capture', 'traffic', $r('app.string.native_feature_capture'), $r('app.string.native_feature_capture_hint'), 'capture 实时流量 Live traffic'),
    new NativeFeatureLink('records', 'traffic', $r('app.string.native_feature_records'), $r('app.string.native_feature_records_hint'), 'records 请求搜索 Request search'),
    new NativeFeatureLink('domains', 'settings', $r('app.string.native_feature_domains'), $r('app.string.native_feature_domains_hint'), 'domains 域名过滤 Domain filters', true),
    new NativeFeatureLink('history', 'traffic', $r('app.string.native_feature_history'), $r('app.string.native_feature_history_hint'), 'history 历史记录 History'),
    new NativeFeatureLink('favorites', 'traffic', $r('app.string.native_feature_favorites'), $r('app.string.native_feature_favorites_hint'), 'favorites 收藏夹 Favorites'),
    new NativeFeatureLink('paused', 'traffic', $r('app.string.native_feature_paused'), $r('app.string.native_feature_paused_hint'), 'paused 待处理断点 Paused requests', true),
    new NativeFeatureLink('requestActions', 'traffic', $r('app.string.native_feature_requestActions'), $r('app.string.native_feature_requestActions_hint'), 'requestActions 请求操作 Request actions'),
    new NativeFeatureLink('media', 'traffic', $r('app.string.native_feature_media'), $r('app.string.native_feature_media_hint'), 'media 媒体预览 Media preview', true),
    new NativeFeatureLink('block', 'rules', $r('app.string.native_feature_block'), $r('app.string.native_feature_block_hint'), 'block 请求屏蔽 Request blocking'),
    new NativeFeatureLink('breakpoint', 'rules', $r('app.string.native_feature_breakpoint'), $r('app.string.native_feature_breakpoint_hint'), 'breakpoint 断点规则 Breakpoint rules', true),
    new NativeFeatureLink('rewrite', 'rules', $r('app.string.native_feature_rewrite'), $r('app.string.native_feature_rewrite_hint'), 'rewrite 请求重写 Rewrite'),
    new NativeFeatureLink('map', 'rules', $r('app.string.native_feature_map'), $r('app.string.native_feature_map_hint'), 'map 请求映射 Map'),
    new NativeFeatureLink('crypto', 'rules', $r('app.string.native_feature_crypto'), $r('app.string.native_feature_crypto_hint'), 'crypto 加解密规则 Crypto rules', true),
    new NativeFeatureLink('scripts', 'rules', $r('app.string.native_feature_scripts'), $r('app.string.native_feature_scripts_hint'), 'scripts 脚本规则 Script rules'),
    new NativeFeatureLink('surge', 'rules', $r('app.string.native_feature_surge'), $r('app.string.native_feature_surge_hint'), 'surge Surge 规则 Traffic rules'),
    new NativeFeatureLink('plugin', 'rules', $r('app.string.native_feature_plugin'), $r('app.string.native_feature_plugin_hint'), 'plugin 插件 Plugins'),
    new NativeFeatureLink('hosts', 'rules', $r('app.string.native_feature_hosts'), $r('app.string.native_feature_hosts_hint'), 'hosts Hosts Hosts'),
    new NativeFeatureLink('environment', 'rules', $r('app.string.native_feature_environment'), $r('app.string.native_feature_environment_hint'), 'environment 环境变量 Environment'),
    new NativeFeatureLink('http', 'tools', $r('app.string.native_feature_http'), $r('app.string.native_feature_http_hint'), 'http HTTP 调试 HTTP client'),
    new NativeFeatureLink('websocket', 'tools', $r('app.string.native_feature_websocket'), $r('app.string.native_feature_websocket_hint'), 'websocket WebSocket WebSocket'),
    new NativeFeatureLink('javascript', 'tools', $r('app.string.native_feature_javascript'), $r('app.string.native_feature_javascript_hint'), 'javascript JavaScript JavaScript'),
    new NativeFeatureLink('replay', 'tools', $r('app.string.native_feature_replay'), $r('app.string.native_feature_replay_hint'), 'replay 请求重放 Replay', true),
    new NativeFeatureLink('qr', 'tools', $r('app.string.native_feature_qr'), $r('app.string.native_feature_qr_hint'), 'qr 二维码 QR code'),
    new NativeFeatureLink('xml', 'tools', $r('app.string.native_feature_xml'), $r('app.string.native_feature_xml_hint'), 'xml XML XML'),
    new NativeFeatureLink('compare', 'tools', $r('app.string.native_feature_compare'), $r('app.string.native_feature_compare_hint'), 'compare 文本对比 Text comparison'),
    new NativeFeatureLink('text', 'tools', $r('app.string.native_feature_text'), $r('app.string.native_feature_text_hint'), 'text 文本编辑 Text editor'),
    new NativeFeatureLink('unicode', 'tools', $r('app.string.native_feature_unicode'), $r('app.string.native_feature_unicode_hint'), 'unicode Unicode Unicode'),
    new NativeFeatureLink('aes', 'tools', $r('app.string.native_feature_aes'), $r('app.string.native_feature_aes_hint'), 'aes AES AES'),
    new NativeFeatureLink('regexp', 'tools', $r('app.string.native_feature_regexp'), $r('app.string.native_feature_regexp_hint'), 'regexp 正则表达式 Regular expression'),
    new NativeFeatureLink('certificateHash', 'tools', $r('app.string.native_feature_certificateHash'), $r('app.string.native_feature_certificateHash_hint'), 'certificateHash 证书哈希 Certificate hash'),
    new NativeFeatureLink('jsonTree', 'tools', $r('app.string.native_feature_jsonTree'), $r('app.string.native_feature_jsonTree_hint'), 'jsonTree JSON 树 JSON tree'),
    new NativeFeatureLink('settings', 'settings', $r('app.string.native_feature_settings'), $r('app.string.native_feature_settings_hint'), 'settings 设置 Settings'),
    // App filtering is real again: it edits the mihomo VPN filter instead of the
    // retired capture engine's request_apps.json (NativeWorkspace routes 'apps'
    // to mihomo/pages/MihomoAppFilter).
    new NativeFeatureLink('apps', 'settings', $r('app.string.native_feature_apps'), $r('app.string.native_feature_apps_hint'), 'apps 应用过滤 App filters'),
    // These legacy capture-engine document editors write request_*.json documents
    // that the mihomo data plane never reads (LegacyRules only migrates surge,
    // block, map, rewrite, hosts and plugin). Keep the catalog rows for the
    // frozen 44-feature contract and localized titles, but do not offer editors
    // that cannot affect the active proxy.
    new NativeFeatureLink('network', 'settings', $r('app.string.native_feature_network'), $r('app.string.native_feature_network_hint'), 'network 网络设置 Network settings', true),
    new NativeFeatureLink('preferences', 'settings', $r('app.string.native_feature_preferences'), $r('app.string.native_feature_preferences_hint'), 'preferences 界面与偏好 Appearance and preferences', true),
    // The legacy native CA editor manages SupportRoot/ca.crt, but the active
    // mihomo data plane signs with filesDir/mihomo/mitm. The certificate wizard
    // in mihomo/pages/MihomoMitm is the single CA setting; keep this catalog
    // entry for the frozen 44-feature contract and localized title only.
    new NativeFeatureLink('certificates', 'settings', $r('app.string.native_feature_certificates'), $r('app.string.native_feature_certificates_hint'), 'certificates CA 证书 CA certificates', true),
    new NativeFeatureLink('clientCertificates', 'settings', $r('app.string.native_feature_clientCertificates'), $r('app.string.native_feature_clientCertificates_hint'), 'clientCertificates 客户端证书 Client certificates', true),
    new NativeFeatureLink('weakNetwork', 'settings', $r('app.string.native_feature_weakNetwork'), $r('app.string.native_feature_weakNetwork_hint'), 'weakNetwork 弱网模拟 Network conditions', true),
    new NativeFeatureLink('reports', 'settings', $r('app.string.native_feature_reports'), $r('app.string.native_feature_reports_hint'), 'reports 流量上报 Traffic reporting', true),
    // A2 decision 4: the embedded 51-tool capture MCP service is retired; the
    // active stdio server (8 mihomo tools) lives outside the app.
    new NativeFeatureLink('mcp', 'settings', $r('app.string.native_feature_mcp'), $r('app.string.native_feature_mcp_hint'), 'mcp MCP 服务 MCP service', true),
    new NativeFeatureLink('remote', 'settings', $r('app.string.native_feature_remote'), $r('app.string.native_feature_remote_hint'), 'remote 远程设备 Remote devices', true),
    new NativeFeatureLink('highlight', 'settings', $r('app.string.native_feature_highlight'), $r('app.string.native_feature_highlight_hint'), 'highlight 关键词高亮 Keyword highlights', true),
    new NativeFeatureLink('about', 'settings', $r('app.string.native_feature_about'), $r('app.string.native_feature_about_hint'), 'about 关于 About'),
    new NativeFeatureLink('features', 'settings', $r('app.string.native_feature_features'), $r('app.string.native_feature_features_hint'), 'features 全部功能 All features'),
  ];
  static find(id: string): NativeFeatureLink | undefined { return NativeUiCatalog.features.find((item: NativeFeatureLink) => item.id === id); }
  /** Entries an interactive list may offer. Hidden rows remain addressable by contract. */
  static visibleFeatures(): NativeFeatureLink[] {
    return NativeUiCatalog.features.filter((item: NativeFeatureLink) => !item.hidden);
  }
  static visible(id: string): boolean {
    const item: NativeFeatureLink | undefined = NativeUiCatalog.find(id);
    return item !== undefined && !item.hidden;
  }
  static matches(item: NativeFeatureLink, query: string): boolean {
    return item.keywords.toLowerCase().includes(query.trim().toLowerCase());
  }
  static title(id: string): ResourceStr { return NativeUiCatalog.find(id)?.title ?? id; }
}
