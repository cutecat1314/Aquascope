/**
 * Optional Streamable HTTP transport (stateless, loopback only).
 *
 * - binds 127.0.0.1 only; a request from another interface cannot reach it;
 * - `Origin` is validated: browser clients must be explicitly allow-listed,
 *   anything else gets 403 before the MCP transport sees the request;
 * - stateless: the SDK requires a fresh transport (and server) per HTTP
 *   request when `sessionIdGenerator` is undefined, so every request is fully
 *   independent and carries no session identifier.
 */

import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js';
import { createServer as createMcpServer } from './server.ts';
import type { ServerOptions } from './server.ts';
import { decideOrigin } from './origin.ts';

export interface HttpServerOptions extends ServerOptions {
  port: number;
  allowedOrigins: string[];
}

const MCP_PATH = '/mcp';

function writeJson(res: ServerResponse, status: number, payload: unknown): void {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
  res.end(JSON.stringify(payload));
}

function readBody(req: IncomingMessage): Promise<string> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let total = 0;
    req.on('data', (chunk: Buffer) => {
      total += chunk.length;
      // MCP frames are small; refuse anything beyond 8 MiB instead of buffering forever.
      if (total > 8 * 1024 * 1024) {
        reject(new Error('request body exceeds 8 MiB'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

export async function startHttp(options: HttpServerOptions): Promise<{ port: number; close: () => Promise<void> }> {
  const httpServer = createServer(async (req: IncomingMessage, res: ServerResponse) => {
    const path = (req.url ?? '').split('?')[0];
    const decision = decideOrigin(req.headers.origin, options.allowedOrigins);
    if (!decision.allowed) {
      writeJson(res, 403, {
        jsonrpc: '2.0',
        id: null,
        error: { code: -32000, message: decision.reason ?? 'forbidden origin' }
      });
      return;
    }
    if (path === '/health' && (req.method === 'GET' || req.method === 'HEAD')) {
      res.writeHead(200, { 'Content-Type': 'text/plain', 'Cache-Control': 'no-store' });
      res.end('ok');
      return;
    }
    if (path !== MCP_PATH) {
      writeJson(res, 404, { jsonrpc: '2.0', id: null, error: { code: -32601, message: 'not found' } });
      return;
    }
    if (req.method !== 'POST') {
      // Stateless mode keeps no stream to resume or session to delete.
      writeJson(res, 405, {
        jsonrpc: '2.0',
        id: null,
        error: { code: -32000, message: 'stateless transport accepts POST only' }
      });
      return;
    }
    let parsedBody: unknown = undefined;
    try {
      const text = await readBody(req);
      if (text.length > 0) {
        try {
          parsedBody = JSON.parse(text);
        } catch {
          writeJson(res, 400, {
            jsonrpc: '2.0',
            id: null,
            error: { code: -32700, message: 'invalid JSON body' }
          });
          return;
        }
      }
    } catch (error) {
      writeJson(res, 413, {
        jsonrpc: '2.0',
        id: null,
        error: { code: -32600, message: error instanceof Error ? error.message : 'unreadable body' }
      });
      return;
    }

    const mcpServer = createMcpServer(options);
    const transport = new StreamableHTTPServerTransport({
      sessionIdGenerator: undefined,
      enableJsonResponse: true
    });
    try {
      await mcpServer.connect(transport);
      await transport.handleRequest(req, res, parsedBody);
    } catch (error) {
      process.stderr.write(
        `aquascope-mcp http error: ${error instanceof Error ? (error.stack ?? error.message) : String(error)}\n`
      );
      if (!res.headersSent) {
        writeJson(res, 500, {
          jsonrpc: '2.0',
          id: null,
          error: { code: -32603, message: error instanceof Error ? error.message : 'internal error' }
        });
      }
    } finally {
      res.on('close', () => {
        void transport.close();
        void mcpServer.close();
      });
    }
  });

  await new Promise<void>((resolve, reject) => {
    httpServer.once('error', reject);
    httpServer.listen(options.port, '127.0.0.1', () => {
      httpServer.off('error', reject);
      resolve();
    });
  });
  const address = httpServer.address();
  const boundPort = typeof address === 'object' && address !== null ? address.port : options.port;
  process.stderr.write(
    `aquascope-mcp ready on http://127.0.0.1:${boundPort}${MCP_PATH} ` +
      `(stateless; allowed origins: ${options.allowedOrigins.length > 0 ? options.allowedOrigins.join(', ') : 'none'})\n`
  );

  return {
    port: boundPort,
    close: async () => {
      await new Promise<void>((resolve) => httpServer.close(() => resolve()));
    }
  };
}
