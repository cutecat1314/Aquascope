/**
 * Pure helpers for the kernel `/traffic` WebSocket (`hub/route/server.go:371`).
 *
 * The kernel pushes one frame per second: `up` / `down` are the bytes moved during that
 * tick, `upTotal` / `downTotal` are cumulative. Nothing here estimates a rate — a frame
 * that is not a traffic frame yields `null` and the caller keeps its previous value.
 */
import { KernelTrafficFrame } from './ApiContracts';
import { formatBytes } from './ConnectionsModel';

export interface TrafficRates {
  up: string;
  down: string;
  upTotal: string;
  downTotal: string;
}

function isCount(value: number | undefined): boolean {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0;
}

export function parseTrafficFrame(json: string): TrafficRates | null {
  let frame: KernelTrafficFrame | null = null;
  try {
    frame = JSON.parse(json) as KernelTrafficFrame;
  } catch (err) {
    return null;
  }
  if (frame === null || typeof frame !== 'object') {
    return null;
  }
  if (!isCount(frame.up) || !isCount(frame.down) || !isCount(frame.upTotal) || !isCount(frame.downTotal)) {
    return null;
  }
  return {
    up: `${formatBytes(frame.up, true)}/s`,
    down: `${formatBytes(frame.down, true)}/s`,
    upTotal: formatBytes(frame.upTotal, true),
    downTotal: formatBytes(frame.downTotal, true)
  };
}
