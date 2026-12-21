/**
 * MCP stdio server: registers the Aquascope tool catalogue on the low-level
 * JSON-RPC Server from the official TypeScript SDK.
 *
 * stdout is reserved for protocol frames; diagnostics go to stderr only.
 */

import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { CallToolRequestSchema, ListToolsRequestSchema } from '@modelcontextprotocol/sdk/types.js';
import { ControllerClient } from './controller.ts';
import { serializeForMcp, TOOL_DEFINITIONS, findTool } from './tools.ts';

export interface ServerOptions {
  controllerUrl: string;
  secret: string;
  mitmAdminUrl?: string;
}

export function createServer(options: ServerOptions): Server {
  const client = new ControllerClient({
    baseUrl: options.controllerUrl,
    secret: options.secret,
    mitmAdminUrl: options.mitmAdminUrl
  });
  const server = new Server({ name: 'aquascope-mcp', version: '0.1.0' }, { capabilities: { tools: {} } });

  server.setRequestHandler(ListToolsRequestSchema, async () => ({
    tools: TOOL_DEFINITIONS.map((tool) => ({
      name: tool.name,
      description: tool.description,
      inputSchema: tool.inputSchema
    }))
  }));

  server.setRequestHandler(CallToolRequestSchema, async (request) => {
    const name = request.params.name;
    const tool = findTool(name);
    if (!tool) {
      return {
        content: [
          {
            type: 'text' as const,
            text: `unknown tool "${name}". ${TOOL_DEFINITIONS.map((entry) => entry.name).join(', ')}`
          }
        ],
        isError: true
      };
    }
    try {
      const args = (request.params.arguments ?? {}) as Record<string, unknown>;
      const result = await tool.handler(client, args);
      return { content: [{ type: 'text' as const, text: serializeForMcp(result) }] };
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      return { content: [{ type: 'text' as const, text: `tool "${name}" failed: ${message}` }], isError: true };
    }
  });

  return server;
}

export async function runStdio(options: ServerOptions): Promise<void> {
  const server = createServer(options);
  const transport = new StdioServerTransport();
  await server.connect(transport);
  process.stderr.write('aquascope-mcp ready on stdio\n');
}
