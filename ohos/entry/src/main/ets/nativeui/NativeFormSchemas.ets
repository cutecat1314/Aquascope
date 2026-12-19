import { NativeFormSpec } from './NativeFormTypes';
import { NativeFormLabels } from './NativeFormLabels';

export class NativeFormSchemas {
  static field(id: string, kind: string = 'text', choices: string[] = [], fallback: string = ''): NativeFormSpec {
    const spec = new NativeFormSpec(id, NativeFormLabels.title(id), kind, choices); spec.fallback = fallback; return spec;
  }
  static number(id: string, minimum: number, maximum: number, fallback: string = ''): NativeFormSpec {
    const spec = NativeFormSchemas.field(id, 'number', [], fallback); spec.minimum = minimum; spec.maximum = maximum; return spec;
  }
  static list(id: string, schema: string, kind: string = 'collection'): NativeFormSpec {
    const spec = NativeFormSchemas.field(id, kind); spec.schema = schema; return spec;
  }
  static specs(feature: string): NativeFormSpec[] {
    const f = NativeFormSchemas.field, n = NativeFormSchemas.number, l = NativeFormSchemas.list;
    const base = [f('enabled','bool',[],'true'),f('name'),f('url', 'text', [], '*')];
    switch (feature) {
      // A2: only the migrated subset is offered. Local bodies reach the MITM
      // proxy; script maps have no hook in the pinned kernel.
      case 'map': return [...base, f('type','choice',['local'],'local'), l('item','mapItem','group')];
      case 'mapItem': return [n('statusCode',100,599,'200'),l('headers','header','pairs'),f('body','multiline'),f('bodyType','choice',['text','base64','file'],'text'),f('bodyFile'),f('script','code')];
      case 'rewrite': return [...base,f('method','choice',['','GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS']),f('type','choice',['requestReplace','responseReplace','requestUpdate','responseUpdate','redirect'],'requestUpdate'),l('items','rewriteItem')];
      // A2: the bridge executes URL rewrites only. Header/body/query and
      // request-line operations stay in the legacy documents but are no longer
      // offered as new rules; the migration report lists existing ones.
      case 'rewriteItem': return [f('enabled','bool',[],'true'),f('type','choice',['redirect'],'redirect'),l('values','rewriteValues','group')];
      case 'rewriteValues': return [f('key'),f('value','multiline'),f('useRegex','bool',[],'true'),f('redirectUrl'),f('method','choice',['','GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS']),f('path'),f('queryParam'),n('statusCode',0,599),l('headers','header','pairs'),f('body','multiline'),f('bodyType','choice',['text','base64','file'],'text'),f('bodyFile')];
      case 'crypto': return [f('enabled','bool',[],'true'),f('name'),f('urlPattern','text',[],'*'),f('field'),l('config','cryptoConfig','group')];
      case 'cryptoConfig': return [f('key','secret'),f('iv','secret'),f('mode','choice',['ECB','CBC'],'ECB'),f('padding','choice',['PKCS7','ZeroPadding','NoPadding'],'PKCS7'),f('keyLength','numericChoice',['128','192','256'],'128'),f('ivSource','choice',['manual','prefix'],'manual'),n('ivPrefixLength',0,65536,'16')];
      case 'weakNetwork': return [...base,n('latencyMs',0,3600000,'0'),n('bandwidthKbps',0,2147483647,'0'),n('failureRate',0,1,'0')];
      case 'network':
      case 'settings': return [f('port','port'),f('enableSsl','bool'),f('enabledHttp2','bool'),f('enableSocks5','bool'),f('startup','bool'),f('proxyPassDomains','multiline'),n('historyCacheTime',0,2147483647),l('externalProxy','externalProxy','group'),l('whitelist','hostFilter','group'),l('blacklist','hostFilter','group')];
      case 'externalProxy': return [f('enabled','bool'),f('capturePacket','bool',[],'true'),f('host'),f('port','optionalPort'),f('username'),f('password','secret')];
      case 'hostFilter': return [f('enabled','bool'),f('list','lines')];
      case 'apps': return [f('appWhitelistEnabled','bool'),f('appWhitelist','lines'),f('appBlacklist','lines')];
      case 'preferences': return [f('theme','choice',['system','light','dark'],'system'),f('locale','choice',['','zh-CN','en-US']),f('accent'),f('clearConfirm','bool',[],'true')];
      case 'variable': return [f('enabled','bool',[],'true'),f('key'),f('value','multiline')];
      case 'header': return [f('name'),f('value','multiline')];
      case 'clientCertificates': return [f('enabled','bool',[],'true'),l('list','clientCertificate')];
      case 'clientCertificate': return [f('enabled','bool',[],'true'),f('id'),f('name'),f('domains','lines')];
      case 'reports': return [l('$root','report')];
      case 'highlight': return [f('highlightEnabled','bool',[],'true'),l('highlightKeywords','keyword','pairs')];
      case 'report': return [f('enabled','bool',[],'true'),f('name'),f('serverUrl')];
      case 'remote': return [l('$root','remoteDevice')];
      case 'remoteDevice': return [f('name'),f('host'),f('port','optionalPort')];
      case 'block':
        // A2: the proxy blocks at request time; response blocking has no hook.
        return [new NativeFormSpec('enabled', $r('app.string.native_form_enabled'), 'bool'), new NativeFormSpec('url', $r('app.string.native_form_url'), 'text'), new NativeFormSpec('type', $r('app.string.native_form_type'), 'choice', ["blockRequest"])];
      case 'breakpoint':
        return [new NativeFormSpec('enabled', $r('app.string.native_form_enabled'), 'bool'), new NativeFormSpec('url', $r('app.string.native_form_url'), 'text'), new NativeFormSpec('interceptRequest', $r('app.string.native_form_interceptRequest'), 'bool'), new NativeFormSpec('interceptResponse', $r('app.string.native_form_interceptResponse'), 'bool')];
      case 'hosts':
        return [new NativeFormSpec('enabled', $r('app.string.native_form_enabled'), 'bool'), new NativeFormSpec('host', $r('app.string.native_form_host'), 'text'), new NativeFormSpec('toAddress', $r('app.string.native_form_toAddress'), 'text')];
      case 'environment':
        return [new NativeFormSpec('enabled', $r('app.string.native_form_enabled'), 'bool'), new NativeFormSpec('name', $r('app.string.native_form_name'), 'text'), NativeFormSchemas.list('variables', 'variable')];
      case 'scripts':
        return [new NativeFormSpec('enabled', $r('app.string.native_form_enabled'), 'bool'), new NativeFormSpec('name', $r('app.string.native_form_name'), 'text'), NativeFormSchemas.field('urls', 'lines'), new NativeFormSpec('script', $r('app.string.native_form_script'), 'code')];
      case 'surge':
        return [new NativeFormSpec('enabled', $r('app.string.native_form_enabled'), 'bool'),
          new NativeFormSpec('name', $r('app.string.native_form_name'), 'text'),
          // A2: URL-REGEX / USER-AGENT need a request-level matcher the kernel
          // does not provide; the migration report lists existing ones.
          new NativeFormSpec('type', $r('app.string.native_fields_type'), 'choice', ['DOMAIN', 'DOMAIN-SUFFIX', 'DOMAIN-KEYWORD', 'IP-CIDR', 'IP-CIDR6', 'DEST-PORT', 'FINAL']),
          new NativeFormSpec('value', $r('app.string.native_fields_value'), 'text'),
          new NativeFormSpec('policy', $r('app.string.native_fields_policy'), 'choice', ['DIRECT', 'PROXY', 'REJECT', 'REJECT-DROP'])];
      case 'plugin':
        return [new NativeFormSpec('enabled', $r('app.string.native_form_enabled'), 'bool'),
          new NativeFormSpec('name', $r('app.string.native_form_name'), 'text'),
          new NativeFormSpec('description', $r('app.string.native_fields_description'), 'multiline'),
          new NativeFormSpec('module', $r('app.string.native_fields_module'), 'multiline'),
          NativeFormSchemas.list('files', 'pluginFile', 'pairs')];
      case 'domains':
        return [new NativeFormSpec('proxyPassDomains', $r('app.string.native_form_proxyPassDomains'), 'multiline')];
      default: return [];
    }
  }
}
