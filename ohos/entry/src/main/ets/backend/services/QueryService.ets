export type SearchField = 'url' | 'method' | 'responseContentType' |
  'requestHeader' | 'requestBody' | 'responseHeader' | 'responseBody';

export type SearchSort = 'none' | 'started' | 'duration' | 'status' | 'method' | 'url';

export interface SearchDocument {
  recordId: number;
  activeId: string;
  archiveId: string;
  originalId: string;
  exportId: string;
  method: string;
  url: string;
  requestHeaders: Map<string, string[]>;
  responseHeaders: Map<string, string[]>;
  requestBody: string;
  responseBody: string;
  requestContentType: string;
  responseContentType: string;
  protocol: string;
  status: number;
  durationMs: number;
  startedMs: number;
  requestFrames: string[];
  responseFrames: string[];
}

export interface SearchQuery {
  keyword: string;
  caseSensitive: boolean;
  regex: boolean;
  fields: SearchField[];
  method: string;
  requestContentType: string;
  responseContentTypes: string[];
  statusFrom: number;
  statusTo: number;
  durationFrom: number;
  durationTo: number;
  protocols: string[];
  sort: SearchSort;
  descending: boolean;
  offset: number;
  limit: number;
  timeoutMs: number;
  startMs: number;
}

export interface SearchHit {
  recordId: number;
  activeId: string;
  archiveId: string;
  originalId: string;
  exportId: string;
  method: string;
  url: string;
  status: number;
  durationMs: number;
  startedMs: number;
}

export interface SearchResult {
  ok: boolean;
  timedOut: boolean;
  hasMore: boolean;
  scanned: number;
  total: number;
  hits: SearchHit[];
  error: string;
}

export function defaultSearchQuery(): SearchQuery {
  return {
    keyword: '',
    caseSensitive: false,
    regex: false,
    fields: [],
    method: '',
    requestContentType: '',
    responseContentTypes: [],
    statusFrom: -1,
    statusTo: -1,
    durationFrom: -1,
    durationTo: -1,
    protocols: [],
    sort: 'none',
    descending: false,
    offset: 0,
    limit: 50,
    timeoutMs: 45000,
    startMs: 0,
  };
}

export class QueryService {
  static search(documents: SearchDocument[], query: SearchQuery,
                nowMs: number): SearchResult {
    const result: SearchResult = {
      ok: true,
      timedOut: false,
      hasMore: false,
      scanned: 0,
      total: 0,
      hits: [],
      error: '',
    };
    const matcher = QueryService.matcher(query);
    const includeFrames = query.protocols.some((item) => item.toLowerCase() === 'ws');
    const matched: SearchDocument[] = [];
    for (const document of documents) {
      if (query.timeoutMs > 0 && query.startMs > 0 &&
          nowMs - query.startMs > query.timeoutMs) {
        result.ok = false;
        result.timedOut = true;
        result.hasMore = true;
        result.error = 'search_timeout';
        break;
      }
      result.scanned += 1;
      if (QueryService.matches(document, query, matcher, includeFrames)) {
        matched.push(document);
      }
    }
    result.total = matched.length;
    if (query.sort !== 'none') {
      matched.sort((left, right) => {
        const compared = QueryService.compare(left, right, query.sort);
        return query.descending ? -compared : compared;
      });
    }
    if (query.offset >= 0 && query.limit > 0 && query.offset < matched.length) {
      result.hits = matched.slice(query.offset, query.offset + query.limit)
        .map((document) => QueryService.hit(document));
      result.hasMore = result.hasMore ||
        query.offset + result.hits.length < matched.length;
    }
    return result;
  }

  static matcher(query: SearchQuery): (text: string) => boolean {
    if (query.keyword.length === 0) {
      return (_: string): boolean => true;
    }
    if (query.regex) {
      let expression: RegExp;
      try {
        expression = new RegExp(query.keyword, query.caseSensitive ? '' : 'i');
      } catch (error) {
        return (_: string): boolean => false;
      }
      return (text: string): boolean => expression.test(text);
    }
    if (query.caseSensitive) {
      return (text: string): boolean => text.includes(query.keyword);
    }
    const lowered = query.keyword.toLowerCase();
    return (text: string): boolean => text.toLowerCase().includes(lowered);
  }

  private static matches(document: SearchDocument, query: SearchQuery,
                         matcher: (text: string) => boolean,
                         includeFrames: boolean): boolean {
    const hasFilters = query.keyword.length > 0 || query.method.length > 0 ||
      query.requestContentType.length > 0 || query.responseContentTypes.length > 0 ||
      query.statusFrom >= 0 || query.statusTo >= 0 ||
      query.durationFrom >= 0 || query.durationTo >= 0 || query.protocols.length > 0;
    if (!hasFilters) {
      return true;
    }
    if (query.method.length > 0 && query.method !== document.method) {
      return false;
    }
    if (query.requestContentType.length > 0 &&
        query.requestContentType !== document.requestContentType) {
      return false;
    }
    if (query.responseContentTypes.length > 0 &&
        !query.responseContentTypes.includes(document.responseContentType)) {
      return false;
    }
    if ((query.statusFrom >= 0 || query.statusTo >= 0) && document.status !== 0) {
      if (query.statusFrom >= 0 && document.status < query.statusFrom) {
        return false;
      }
      if (query.statusTo >= 0 && document.status > query.statusTo) {
        return false;
      }
    }
    if ((query.durationFrom >= 0 || query.durationTo >= 0) && document.status !== 0) {
      if (query.durationFrom >= 0 && document.durationMs < query.durationFrom) {
        return false;
      }
      if (query.durationTo >= 0 && document.durationMs > query.durationTo) {
        return false;
      }
    }
    if (query.protocols.length > 0 &&
        !query.protocols.some((item) => QueryService.protocolMatches(document, item))) {
      return false;
    }
    if (query.keyword.length === 0 || query.fields.length === 0) {
      return true;
    }
    return query.fields.some((field) =>
      QueryService.fieldMatches(document, field, matcher, includeFrames));
  }

  private static fieldMatches(document: SearchDocument, field: SearchField,
                              matcher: (text: string) => boolean,
                              includeFrames: boolean): boolean {
    switch (field) {
      case 'url':
        return matcher(document.url);
      case 'method':
        return matcher(document.method);
      case 'responseContentType':
        return matcher(document.responseContentType);
      case 'requestHeader':
        return QueryService.headerMatches(document.requestHeaders, matcher);
      case 'responseHeader':
        return QueryService.headerMatches(document.responseHeaders, matcher);
      case 'requestBody':
        return matcher(document.requestBody) ||
          (includeFrames && document.requestFrames.some((frame) => matcher(frame)));
      case 'responseBody':
        return matcher(document.responseBody) ||
          (includeFrames && document.responseFrames.some((frame) => matcher(frame)));
      default:
        return false;
    }
  }

  private static headerMatches(headers: Map<string, string[]>,
                               matcher: (text: string) => boolean): boolean {
    for (const entry of headers.entries()) {
      if (matcher(entry[0]) || entry[1].some((value) => matcher(value))) {
        return true;
      }
    }
    return false;
  }

  private static protocolMatches(document: SearchDocument, protocol: string): boolean {
    const lowered = protocol.toLowerCase();
    const value = document.protocol.toLowerCase();
    if (lowered === 'http') {
      return document.url.startsWith('http://');
    }
    if (lowered === 'https') {
      return document.url.startsWith('https://');
    }
    if (lowered === 'ws') {
      return value === 'ws' || value === 'websocket';
    }
    if (lowered === 'sse') {
      return value === 'sse';
    }
    if (lowered === 'http1') {
      return value === 'http/1.1' || value === 'http1';
    }
    if (lowered === 'h2') {
      return value === 'http/2' || value === 'h2';
    }
    return false;
  }

  private static compare(left: SearchDocument, right: SearchDocument,
                         sort: SearchSort): number {
    switch (sort) {
      case 'started':
        return left.startedMs - right.startedMs;
      case 'duration':
        return left.durationMs - right.durationMs;
      case 'status':
        return left.status - right.status;
      case 'method':
        return left.method.localeCompare(right.method);
      case 'url':
        return left.url.localeCompare(right.url);
      default:
        return 0;
    }
  }

  private static hit(document: SearchDocument): SearchHit {
    return {
      recordId: document.recordId,
      activeId: document.activeId,
      archiveId: document.archiveId,
      originalId: document.originalId,
      exportId: document.exportId,
      method: document.method,
      url: document.url,
      status: document.status,
      durationMs: document.durationMs,
      startedMs: document.startedMs,
    };
  }
}