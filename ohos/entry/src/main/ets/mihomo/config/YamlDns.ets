/**
 * dns.nameserver editing for the P2 "DNS 高频页面".
 *
 * The controller exposes `dns` read-only in the PATCH /configs schema
 * (hub/route/configs.go configSchema has no dns entry), so changing nameservers goes
 * through the same guarded path as a full config update: rewrite the YAML text, then
 * ConfigReload.applyConfigText validates + reloads + promotes with rollback.
 *
 * Line-oriented on purpose: the template keeps `dns:` as a top-level block and a
 * block-form `nameserver:` list, and keeping every other byte intact is what makes
 * the backup/rollback path predictable.
 */

const LIST_ITEM_PREFIX = '    - ';

function isTopLevel(line: string): boolean {
  return line.length > 0 && line[0] !== ' ' && line[0] !== '\t' && line[0] !== '-';
}

function dnsStartIndex(rows: string[]): number {
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].trim() === 'dns:') {
      return i;
    }
  }
  return -1;
}

/** Index just past the dns block (first top-level line after `dns:`). */
function dnsEndIndex(rows: string[], start: number): number {
  for (let i = start + 1; i < rows.length; i++) {
    if (isTopLevel(rows[i])) {
      return i;
    }
  }
  return rows.length;
}

function splitServers(text: string): string[] {
  const trimmed: string = text.trim();
  if (trimmed.length >= 2 && trimmed.startsWith('[') && trimmed.endsWith(']')) {
    const inner: string = trimmed.substring(1, trimmed.length - 1);
    const parts: string[] = inner.split(',');
    const out: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const server: string = parts[i].trim();
      if (server !== '') {
        out.push(server);
      }
    }
    return out;
  }
  return [];
}

/** Current nameserver list from the dns block; empty when absent/unparsable. */
export function parseNameservers(text: string): string[] {
  const rows: string[] = text.split('\n');
  const start: number = dnsStartIndex(rows);
  if (start < 0) {
    return [];
  }
  const end: number = dnsEndIndex(rows, start);
  for (let i = start + 1; i < end; i++) {
    const trimmed: string = rows[i].trim();
    if (trimmed.startsWith('nameserver:')) {
      const inline: string = trimmed.substring('nameserver:'.length).trim();
      if (inline !== '') {
        return splitServers(inline);
      }
      const servers: string[] = [];
      let j: number = i + 1;
      while (j < end && rows[j].trim().startsWith('- ')) {
        servers.push(rows[j].trim().substring(2).trim());
        j++;
      }
      return servers;
    }
  }
  return [];
}

function validate(servers: string[]): void {
  if (servers.length === 0) {
    throw new Error('nameserver 不能为空');
  }
  for (let i = 0; i < servers.length; i++) {
    const server: string = servers[i];
    if (server.trim() === '' || server.length > 256 || server.indexOf(',') >= 0 ||
      server.indexOf('\n') >= 0 || /\s/.test(server)) {
      throw new Error(`非法 nameserver: ${server}`);
    }
  }
}

/**
 * Rewrites the nameserver list inside the dns block, leaving every other line
 * untouched. A missing dns section gets a fresh block appended.
 */
export function setNameservers(text: string, servers: string[]): string {
  validate(servers);
  const hadTrailingNewline: boolean = text.endsWith('\n');
  const rows: string[] = text.split('\n');
  if (rows.length > 0 && rows[rows.length - 1] === '') {
    rows.pop();
  }
  const start: number = dnsStartIndex(rows);
  if (start < 0) {
    const out: string[] = rows.concat(['dns:', '  nameserver:']);
    for (let i = 0; i < servers.length; i++) {
      out.push(`${LIST_ITEM_PREFIX}${servers[i]}`);
    }
    return `${out.join('\n')}\n`;
  }

  const end: number = dnsEndIndex(rows, start);
  let nameserverLine: number = -1;
  for (let i = start + 1; i < end; i++) {
    if (rows[i].trim().startsWith('nameserver:')) {
      nameserverLine = i;
    }
  }

  const replacement: string[] = ['  nameserver:'];
  for (let i = 0; i < servers.length; i++) {
    replacement.push(`${LIST_ITEM_PREFIX}${servers[i]}`);
  }

  if (nameserverLine < 0) {
    const out: string[] = rows.slice(0, end).concat(replacement).concat(rows.slice(end));
    return `${out.join('\n')}${hadTrailingNewline ? '\n' : ''}`;
  }

  let itemEnd: number = nameserverLine + 1;
  const inline: string = rows[nameserverLine].trim().substring('nameserver:'.length).trim();
  if (inline === '') {
    while (itemEnd < end && rows[itemEnd].trim().startsWith('- ')) {
      itemEnd++;
    }
  }
  const out: string[] = rows.slice(0, nameserverLine).concat(replacement).concat(rows.slice(itemEnd));
  return `${out.join('\n')}${hadTrailingNewline ? '\n' : ''}`;
}
