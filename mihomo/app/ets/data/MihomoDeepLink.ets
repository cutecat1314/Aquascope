/**
 * URL Scheme deep links (`aquascope://…`).
 *
 * Navigation only: a link may open one of the five tabs or one of the mihomo
 * pages, and `console` additionally accepts `?focus=` to open one section of
 * the console page. Nothing else is reachable from a link. Importing a module,
 * toggling one, switching the kernel mode, starting the tunnel or running a
 * script would let any other app change this app's routing through a URL, so
 * those hosts are refused with a reason instead of being implemented.
 *
 * The parser is pure so host tests can pin every accepted and refused shape
 * without a device; the queue below is the hand-over between the ability
 * (which receives the want) and the page (which owns the router).
 */
export interface DeepLinkTarget {
  ok: boolean;
  /** `tab` | `page` | `''` when the link was refused. */
  kind: string;
  /** Tab id for `kind === 'tab'` (`NativeUiStore.switchTab`). */
  tab: string;
  /** Router page for `kind === 'page'`. */
  page: string;
  /** Console section for `console?focus=…`; empty otherwise. */
  focus: string;
  /** Why the link was refused; empty when `ok`. */
  reason: string;
}

export const DEEP_LINK_SCHEME: string = 'aquascope';
export const DEEP_LINK_MAX_LENGTH: number = 256;
export const DEEP_LINK_SEQUENCE_KEY: string = 'mihomoDeepLinkSeq';

const PREFIX: string = DEEP_LINK_SCHEME + '://';
const FOCUS_VALUES: string[] = ['subscription', 'rules', 'dns', 'sniffer', 'tun', 'network', 'settings', 'logs', 'toolbox', 'resources', 'stats'];
/** Hosts that would change state; kept as a list so the refusal is explicit. */
const REFUSED_HOSTS: string[] = [
  'import', 'update', 'enable', 'disable', 'remove', 'delete', 'run', 'start',
  'stop', 'mode', 'vpn', 'select', 'reload', 'proxy'
];

function rejected(reason: string): DeepLinkTarget {
  return { ok: false, kind: '', tab: '', page: '', focus: '', reason: reason };
}

function tabFor(host: string): string {
  if (host === 'dashboard') return 'capture';
  if (host === 'policy') return 'tools';
  if (host === 'requests') return 'requests';
  if (host === 'config') return 'config';
  if (host === 'settings') return 'settings';
  return '';
}

function pageFor(host: string): string {
  if (host === 'modules') return 'mihomo/pages/MihomoModules';
  if (host === 'scripts') return 'mihomo/pages/MihomoScripts';
  if (host === 'mitm') return 'mihomo/pages/MihomoMitm';
  if (host === 'console') return 'mihomo/pages/MihomoIndex';
  return '';
}

/** Parses one `aquascope://` link into a navigation target; never throws. */
export function parseDeepLink(uri: string): DeepLinkTarget {
  if (typeof uri !== 'string' || uri.trim().length === 0) {
    return rejected('链接为空');
  }
  const value = uri.trim();
  if (value.length > DEEP_LINK_MAX_LENGTH) {
    return rejected('链接过长');
  }
  if (value.indexOf('#') >= 0) {
    return rejected('不支持的片段');
  }
  if (value.toLowerCase().substring(0, PREFIX.length) !== PREFIX) {
    return rejected('不是 aquascope:// 链接');
  }
  let rest = value.substring(PREFIX.length);
  const question = rest.indexOf('?');
  const query = question < 0 ? '' : rest.substring(question + 1);
  if (question >= 0) {
    rest = rest.substring(0, question);
  }
  const slash = rest.indexOf('/');
  if (slash >= 0) {
    if (rest.substring(slash).replace(/\/+$/, '').length > 0) {
      return rejected('不支持的路径');
    }
    rest = rest.substring(0, slash);
  }
  const host = rest.toLowerCase();
  if (host.length === 0) {
    return rejected('缺少目标');
  }
  if (REFUSED_HOSTS.indexOf(host) >= 0) {
    return rejected('深链只用于打开页面，不支持远程执行操作');
  }
  const tab = tabFor(host);
  const page = pageFor(host);
  if (tab.length === 0 && page.length === 0) {
    return rejected('未知的目标');
  }
  let focus = '';
  if (question >= 0 && query.length === 0) {
    return rejected('不支持的参数');
  }
  if (query.length > 0) {
    if (host !== 'console') {
      return rejected('该目标不接受参数');
    }
    const parts = query.split('&');
    if (parts.length !== 1) {
      return rejected('不支持的参数');
    }
    const equals = parts[0].indexOf('=');
    if (equals <= 0 || parts[0].substring(0, equals).toLowerCase() !== 'focus') {
      return rejected('不支持的参数');
    }
    const wanted = parts[0].substring(equals + 1).toLowerCase();
    if (FOCUS_VALUES.indexOf(wanted) < 0) {
      return rejected('未知的控制台分区');
    }
    focus = wanted;
  }
  if (tab.length > 0) {
    return { ok: true, kind: 'tab', tab: tab, page: '', focus: '', reason: '' };
  }
  return { ok: true, kind: 'page', tab: '', page: page, focus: focus, reason: '' };
}

let pending: DeepLinkTarget | null = null;
let sequence: number = 0;

/**
 * Stores the newest link and returns the next sequence number. The ability
 * publishes that number through AppStorage so an already mounted page is
 * woken; a page that is not mounted yet reads the queue in `aboutToAppear`.
 */
export function queueDeepLink(target: DeepLinkTarget): number {
  pending = target;
  sequence += 1;
  return sequence;
}

/** Returns the queued link once and clears it; later calls return `null`. */
export function takeDeepLink(): DeepLinkTarget | null {
  const target = pending;
  pending = null;
  return target;
}
