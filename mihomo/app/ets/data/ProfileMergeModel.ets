/**
 * Pure-ArkTS multi-profile YAML merger.
 * Extracts proxy node blocks from multiple Clash YAML profiles, prefixes and deduplicates
 * node names, and generates a clean unified Clash YAML with per-source groups, PROXY, and AUTO.
 */

export interface MergeProfileInput {
  name: string;
  content: string;
}

export interface MergeProfileOutcome {
  ok: boolean;
  yaml: string;
  nodeCount: number;
  sourceCount: number;
  error: string;
}

interface ExtractedProxyBlock {
  rawLines: string[];
  originalName: string;
  flowLine: boolean;
}

function isTopLevel(line: string): boolean {
  return line.length > 0 && line[0] !== ' ' && line[0] !== '\t' && line[0] !== '-' && line[0] !== '#';
}

function unquote(v: string): string {
  const t = v.trim();
  if ((t.startsWith('"') && t.endsWith('"')) || (t.startsWith("'") && t.endsWith("'"))) {
    return t.substring(1, t.length - 1);
  }
  return t;
}

function extractNameFromBlock(lines: string[], flowLine: boolean): string {
  if (flowLine && lines.length > 0) {
    const trimmed = lines[0].trim();
    const m = /(?:"name"|'name'|\bname)\s*:\s*("([^"]*)"|'([^']*)'|([^,}\r\n]+))/.exec(trimmed);
    if (m !== null) {
      return (m[2] ?? m[3] ?? m[4] ?? '').trim();
    }
    return '';
  }
  for (let i = 0; i < lines.length; i++) {
    const m = /^\s*(?:-\s*)?name\s*:\s*(.+)$/.exec(lines[i]);
    if (m !== null) {
      return unquote(m[1]);
    }
  }
  return '';
}

function rewriteNameInBlock(block: ExtractedProxyBlock, newName: string): string[] {
  const quoted = JSON.stringify(newName);
  if (block.flowLine && block.rawLines.length > 0) {
    const updated = block.rawLines[0].replace(
      /((?:"name"|'name'|\bname)\s*:\s*)("[^"]*"|'[^']*'|[^,}\r\n]+)/,
      `$1${quoted}`
    );
    return [`  - ${updated.trim().replace(/^-\s*/, '')}`];
  }
  const out: string[] = [];
  let replaced = false;
  for (let i = 0; i < block.rawLines.length; i++) {
    const line = block.rawLines[i];
    if (!replaced && /^\s*(?:-\s*)?name\s*:/.test(line)) {
      replaced = true;
      out.push(line.replace(/^(\s*(?:-\s*)?name\s*:\s*).+$/, `$1${quoted}`));
    } else {
      out.push(line);
    }
  }
  return out;
}

function extractProxyBlocks(yaml: string): ExtractedProxyBlock[] {
  const rows = yaml.split(/\r?\n/);
  let start = -1;
  let end = rows.length;
  for (let i = 0; i < rows.length; i++) {
    if (isTopLevel(rows[i]) && rows[i].trim() === 'proxies:') {
      start = i;
      break;
    }
  }
  if (start < 0) {
    return [];
  }
  for (let i = start + 1; i < rows.length; i++) {
    if (isTopLevel(rows[i])) {
      end = i;
      break;
    }
  }
  const blocks: ExtractedProxyBlock[] = [];
  let itemIndent = -1;
  let current: string[] = [];
  let currentFlow = false;

  const flush = (): void => {
    if (current.length === 0) return;
    const name = extractNameFromBlock(current, currentFlow);
    if (name.length > 0) {
      blocks.push({ rawLines: current, originalName: name, flowLine: currentFlow });
    }
    current = [];
    currentFlow = false;
  };

  for (let i = start + 1; i < end; i++) {
    const line = rows[i];
    const trimmed = line.trim();
    if (trimmed.length === 0 || trimmed.startsWith('#')) {
      continue;
    }
    const indent = line.length - line.trimStart().length;
    if (trimmed.startsWith('- ')) {
      if (itemIndent < 0 || indent <= itemIndent) {
        flush();
        itemIndent = indent;
        const afterDash = trimmed.substring(2).trim();
        currentFlow = afterDash.startsWith('{');
        current = [line];
        if (currentFlow) {
          flush();
        }
        continue;
      }
    }
    if (current.length > 0) {
      current.push(line);
    }
  }
  flush();
  return blocks;
}

export function mergeProfileYamls(
  inputs: MergeProfileInput[],
  testUrl: string = 'https://www.gstatic.com/generate_204'
): MergeProfileOutcome {
  if (inputs.length < 2) {
    return { ok: false, yaml: '', nodeCount: 0, sourceCount: inputs.length, error: '至少选择 2 个配置进行合并' };
  }
  const usedNames: Set<string> = new Set<string>(['DIRECT', 'REJECT', 'PROXY', 'AUTO', 'GLOBAL']);
  const allNodeNames: string[] = [];
  const proxyYamlLines: string[] = [];
  const sourceGroupNames: string[] = [];
  const sourceGroupBlocks: string[] = [];
  let usedSources = 0;

  for (let s = 0; s < inputs.length; s++) {
    const prefix = inputs[s].name.trim().replace(/[\r\n]/g, '') || `Profile${s + 1}`;
    const blocks = extractProxyBlocks(inputs[s].content);
    if (blocks.length === 0) {
      continue;
    }
    usedSources++;
    const memberNames: string[] = [];
    for (let b = 0; b < blocks.length; b++) {
      const candidateBase = `[${prefix}] ${blocks[b].originalName}`;
      let unique = candidateBase;
      let suffix = 2;
      while (usedNames.has(unique)) {
        unique = `${candidateBase}-${suffix}`;
        suffix++;
      }
      usedNames.add(unique);
      allNodeNames.push(unique);
      memberNames.push(unique);
      const rewritten = rewriteNameInBlock(blocks[b], unique);
      for (let r = 0; r < rewritten.length; r++) {
        proxyYamlLines.push(rewritten[r]);
      }
    }
    let grpName = `源·${prefix}`;
    let gSuffix = 2;
    while (usedNames.has(grpName)) {
      grpName = `源·${prefix}-${gSuffix}`;
      gSuffix++;
    }
    usedNames.add(grpName);
    sourceGroupNames.push(grpName);
    sourceGroupBlocks.push(
      `  - name: ${JSON.stringify(grpName)}`,
      '    type: select',
      '    proxies:',
      ...memberNames.map((n: string) => `      - ${JSON.stringify(n)}`)
    );
  }

  if (allNodeNames.length === 0) {
    return { ok: false, yaml: '', nodeCount: 0, sourceCount: 0, error: '所选配置中未提取到有效 proxies 节点' };
  }

  const selectorMembers = ['AUTO', ...sourceGroupNames, ...allNodeNames, 'DIRECT'];
  const lines: string[] = [
    'mixed-port: 7890',
    'allow-lan: false',
    'mode: rule',
    'log-level: info',
    'ipv6: true',
    'dns:',
    '  enable: true',
    '  enhanced-mode: fake-ip',
    '  fake-ip-range: 198.18.0.1/16',
    '  nameserver:',
    '    - 223.5.5.5',
    '    - 119.29.29.29',
    'proxies:',
    ...proxyYamlLines,
    'proxy-groups:',
    '  - name: "PROXY"',
    '    type: select',
    '    proxies:',
    ...selectorMembers.map((n: string) => `      - ${JSON.stringify(n)}`),
    '  - name: "AUTO"',
    '    type: url-test',
    `    url: ${JSON.stringify(testUrl)}`,
    '    interval: 300',
    '    tolerance: 50',
    '    proxies:',
    ...allNodeNames.map((n: string) => `      - ${JSON.stringify(n)}`),
    ...sourceGroupBlocks,
    'rules:',
    '  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve',
    '  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve',
    '  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve',
    '  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve',
    '  - GEOIP,CN,DIRECT',
    '  - MATCH,PROXY'
  ];

  return {
    ok: true,
    yaml: lines.join('\n') + '\n',
    nodeCount: allNodeNames.length,
    sourceCount: usedSources,
    error: ''
  };
}
