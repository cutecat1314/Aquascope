/**
 * Pure-ArkTS data model for external proxy/rule providers and Geo database updates.
 */
import { formatBytes } from './ConnectionsModel';

export interface ProviderRow {
  name: string;
  type: string;
  vehicleType: string;
  count: number;
  updatedAt: string;
  subscriptionSummary: string;
}

export interface GeoDbSpec {
  geoType: string;
  fileName: string;
  label: string;
}

export const GEO_DB_SPECS: GeoDbSpec[] = [
  { geoType: 'MMDB', fileName: 'geoip.metadb', label: 'GeoIP (geoip.metadb)' },
  { geoType: 'GeoSite', fileName: 'GeoSite.dat', label: 'GeoSite (GeoSite.dat)' },
  { geoType: 'ASN', fileName: 'ASN.mmdb', label: 'ASN (ASN.mmdb)' }
];

function formatSubscriptionSummary(sub: Record<string, Object> | undefined): string {
  if (sub === undefined || sub === null || typeof sub !== 'object') {
    return '';
  }
  const upload = typeof sub['Upload'] === 'number' ? (sub['Upload'] as number) : 0;
  const download = typeof sub['Download'] === 'number' ? (sub['Download'] as number) : 0;
  const total = typeof sub['Total'] === 'number' ? (sub['Total'] as number) : 0;
  const expire = typeof sub['Expire'] === 'number' ? (sub['Expire'] as number) : 0;
  const parts: string[] = [];
  if (total > 0) {
    parts.push(`已用 ${formatBytes(upload + download, false)} / ${formatBytes(total, false)}`);
  }
  if (expire > 0) {
    const d = new Date(expire * 1000);
    const pad = (v: number): string => v < 10 ? `0${v}` : `${v}`;
    parts.push(`到期 ${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`);
  }
  return parts.join(' · ');
}

function formatUpdatedAt(raw: string): string {
  const trimmed = raw.trim();
  if (trimmed.length === 0 || trimmed.startsWith('0001-01-01')) {
    return '未更新';
  }
  const t = trimmed.indexOf('T');
  if (t > 0) {
    return trimmed.substring(0, Math.min(trimmed.length, t + 6)).replace('T', ' ');
  }
  return trimmed;
}

/** Parses Go handleGetExternalProviders() JSON array into sorted ProviderRow items. */
export function parseExternalProvidersJson(raw: string): ProviderRow[] {
  if (raw.trim().length === 0) {
    return [];
  }
  try {
    const arr = JSON.parse(raw) as Object[];
    if (!Array.isArray(arr)) {
      return [];
    }
    const rows: ProviderRow[] = [];
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i] as Record<string, Object>;
      if (item === null || typeof item !== 'object') {
        continue;
      }
      const name = typeof item['name'] === 'string' ? (item['name'] as string) : '';
      if (name.length === 0) {
        continue;
      }
      const sub = item['subscription-info'] as Record<string, Object> | undefined;
      rows.push({
        name: name,
        type: typeof item['type'] === 'string' ? (item['type'] as string) : 'Provider',
        vehicleType: typeof item['vehicle-type'] === 'string' ? (item['vehicle-type'] as string) : '',
        count: typeof item['count'] === 'number' ? (item['count'] as number) : 0,
        updatedAt: typeof item['update-at'] === 'string' ? formatUpdatedAt(item['update-at'] as string) : '未更新',
        subscriptionSummary: formatSubscriptionSummary(sub)
      });
    }
    rows.sort((a: ProviderRow, b: ProviderRow) => a.name.localeCompare(b.name));
    return rows;
  } catch (_) {
    return [];
  }
}

export function buildUpdateGeoDataRequest(geoType: string, geoName: string): string {
  return JSON.stringify({ 'geo-type': geoType, 'geo-name': geoName });
}
