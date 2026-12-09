export interface HistoryItem {
  name: string;
  path: string;
  requestLength: number;
  fileSize: number;
  createTime: number;
}

export interface HistoryIndex {
  generation: string;
  items: HistoryItem[];
  corrupt: boolean;
}

export interface ArchivePage {
  ok: boolean;
  error: string;
  lines: string[];
  scannedLines: number;
  skipped: number;
  hasMore: boolean;
}

export interface JournalRecovery {
  ok: boolean;
  records: string[];
  truncated: number;
}

interface HistoryItemJson {
  name: string;
  path: string;
  requestLength: number;
  fileSize: number | null;
  createTime: number;
}

export class HistoryStore {
  static parseIndex(text: string, generation: string): HistoryIndex {
    const index: HistoryIndex = {
      generation: generation,
      items: [],
      corrupt: false,
    };
    const trimmed = text.trim();
    if (trimmed.length === 0) {
      return index;
    }
    let parsed: Object;
    try {
      parsed = JSON.parse(trimmed) as Object;
    } catch (error) {
      index.corrupt = true;
      return index;
    }
    if (!Array.isArray(parsed)) {
      index.corrupt = true;
      return index;
    }
    for (const entry of parsed as Object[]) {
      if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
        continue;
      }
      const record = entry as Record<string, Object>;
      index.items.push({
        name: typeof record['name'] === 'string' ? record['name'] as string : '',
        path: typeof record['path'] === 'string' ? record['path'] as string : '',
        requestLength: typeof record['requestLength'] === 'number' ? record['requestLength'] as number : 0,
        fileSize: typeof record['fileSize'] === 'number' ? record['fileSize'] as number : -1,
        createTime: typeof record['createTime'] === 'number' ? record['createTime'] as number : 0,
      });
    }
    return index;
  }

  static encodeIndex(index: HistoryIndex): string {
    const items: HistoryItemJson[] = [];
    for (const item of index.items) {
      items.push({
        name: item.name,
        path: item.path,
        requestLength: item.requestLength,
        fileSize: item.fileSize >= 0 ? item.fileSize : null,
        createTime: item.createTime,
      });
    }
    return JSON.stringify(items);
  }

  static encodeArchiveLine(harJson: string): string {
    return `${harJson},\n`;
  }

  static parseArchive(text: string, offset: number, limit: number): ArchivePage {
    const page: ArchivePage = {
      ok: true,
      error: '',
      lines: [],
      scannedLines: 0,
      skipped: 0,
      hasMore: false,
    };
    const rows = text.split('\n');
    let lineNumber = 0;
    for (let position = 0; position < rows.length; position++) {
      const isLast = position === rows.length - 1;
      if (isLast && rows[position].length === 0) {
        break;
      }
      if (isLast && text.length > 0 && !text.endsWith('\n')) {
        page.skipped += 1;
        break;
      }
      const trimmed = rows[position].trim();
      if (trimmed.length === 0) {
        continue;
      }
      lineNumber += 1;
      page.scannedLines += 1;
      if (lineNumber <= offset) {
        continue;
      }
      if (page.lines.length >= limit) {
        page.hasMore = true;
        break;
      }
      page.lines.push(trimmed.endsWith(',') ? trimmed.substring(0, trimmed.length - 1) : trimmed);
    }
    return page;
  }

  static recoverJournal(text: string): JournalRecovery {
    const recovery: JournalRecovery = {
      ok: true,
      records: [],
      truncated: 0,
    };
    const rows = text.split('\n');
    for (let position = 0; position < rows.length; position++) {
      const isLast = position === rows.length - 1;
      if (isLast && rows[position].length === 0) {
        break;
      }
      if (isLast && text.length > 0 && !text.endsWith('\n')) {
        recovery.truncated += 1;
        break;
      }
      const row = rows[position];
      const tab = row.indexOf('\t');
      if (tab <= 0) {
        recovery.truncated += 1;
        break;
      }
      const length = Number(row.substring(0, tab));
      const payload = row.substring(tab + 1);
      if (!Number.isInteger(length) || length !== payload.length) {
        recovery.truncated += 1;
        break;
      }
      try {
        JSON.parse(payload);
      } catch (error) {
        recovery.truncated += 1;
        break;
      }
      recovery.records.push(payload);
    }
    return recovery;
  }

  static retain(createTime: number, cacheDays: number, now: number): boolean {
    if (cacheDays <= 0 || createTime === 0) {
      return true;
    }
    return createTime >= now - cacheDays * 24 * 60 * 60 * 1000;
  }

  static isStaleLocator(generation: string, currentGeneration: string): boolean {
    return generation !== currentGeneration;
  }

  static tombstoneRelative(archiveName: string): string {
    return `${archiveName}.tombstone`;
  }

  static page(index: HistoryIndex, offset: number, limit: number): HistoryItem[] {
    if (offset < 0 || limit <= 0 || offset >= index.items.length) {
      return [];
    }
    return index.items.slice(offset, offset + limit);
  }
}