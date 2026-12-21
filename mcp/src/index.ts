#!/usr/bin/env node
/**
 * aquascope-mcp entry point.
 *
 * Configuration (environment):
 *   AQUASCOPE_CONTROLLER_URL     loopback controller, default http://127.0.0.1:9090
 *   AQUASCOPE_CONTROLLER_SECRET  controller secret (required, never logged)
 *   AQUASCOPE_MCP_HTTP           "1" enables the optional Streamable HTTP transport (default: stdio)
 *   AQUASCOPE_MCP_HTTP_PORT      HTTP port bound to 127.0.0.1, default 9091
 *   AQUASCOPE_MCP_ALLOWED_ORIGINS comma-separated browser origins allowed by the HTTP transport
 */

import { runStdio } from './server.ts';
import { normalizeBaseUrl } from './controller.ts';
import { parseAllowedOrigins } from './origin.ts';
import { startHttp } from './http.ts';

function httpRequested(): boolean {
  const value = (process.env.AQUASCOPE_MCP_HTTP ?? '').trim().toLowerCase();
  return value === '1' || value === 'true' || value === 'yes';
}

async function main(): Promise<void> {
  const rawUrl = process.env.AQUASCOPE_CONTROLLER_URL ?? 'http://127.0.0.1:9090';
  const rawMitmUrl = process.env.AQUASCOPE_MITM_ADMIN_URL ?? 'http://127.0.0.1:8898';
  const secret = (process.env.AQUASCOPE_CONTROLLER_SECRET ?? '').trim();
  if (secret.length === 0) {
    process.stderr.write(
      'aquascope-mcp: AQUASCOPE_CONTROLLER_SECRET is empty; set it to the secret shown in Aquascope settings\n'
    );
    process.exit(2);
  }
  let controllerUrl: string;
  let mitmAdminUrl: string;
  try {
    controllerUrl = normalizeBaseUrl(rawUrl);
    mitmAdminUrl = normalizeBaseUrl(rawMitmUrl);
  } catch (err) {
    process.stderr.write(`aquascope-mcp: ${err instanceof Error ? err.message : String(err)}\n`);
    process.exit(2);
  }
  if (!httpRequested()) {
    await runStdio({ controllerUrl, secret, mitmAdminUrl });
    return;
  }
  const port = Number(process.env.AQUASCOPE_MCP_HTTP_PORT ?? '9091');
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    process.stderr.write('aquascope-mcp: AQUASCOPE_MCP_HTTP_PORT must be an integer between 1 and 65535\n');
    process.exit(2);
  }
  const allowedOrigins = parseAllowedOrigins(process.env.AQUASCOPE_MCP_ALLOWED_ORIGINS);
  await startHttp({ controllerUrl, secret, port, allowedOrigins });
}

void main();
