# Aquascope MCP Skill

Aquascope's active MCP surface is the **stdio server in `mcp/`**. It wraps the
on-device mihomo `external-controller` and exposes **8 tools**. The old embedded
native capture service and its 51 tools were retired with the legacy data plane
(A2 decision 4); do not call `create_surge_rule`, `list_flows`, `get_flow_body`,
`replay_flow` or the other removed names.

## Connection

- Transport: stdio JSON-RPC. Build and start with `mcp/README.md`
  (`npm run build`, then `node dist/index.js`).
- The server reads the controller URL from `AQUASCOPE_CONTROLLER_URL` and the
  secret from `AQUASCOPE_CONTROLLER_SECRET`. Only `http://127.0.0.1` or
  `http://localhost` is accepted; https, paths and non-loopback hosts are
  rejected.
- On a device, forward the controller first:
  `hdc fport tcp:9090 tcp:9090`. Read the secret in the app's mihomo console.
- The secret is used only as `Authorization: Bearer`; it is never logged or
  persisted by the server. Do not paste it into shared files.

Example client registration (supply the secret through the client's environment
mechanism):

```sh
AQUASCOPE_CONTROLLER_URL=http://127.0.0.1:9090 \
AQUASCOPE_CONTROLLER_SECRET=<secret> \
claude mcp add aquascope_mihomo -- node /path/to/mcp/dist/index.js
```

## Tool surface

The server exposes **8 tools**:

- **Read**: `list_proxies` (groups and nodes), `get_version`,
  `get_recent_connections`, `get_traffic`.
- **Write**: `select_proxy` (switch a group member and read it back),
  `test_delay`, `test_group_delay`, `update_subscription` (refresh a provider).

Tools return JSON text inside the MCP content envelope; decode the envelope and
the nested `text` value before reading fields. Errors include a corrective hint,
for example the legal member list for `select_proxy`.

## Boundaries

- The server is stateless and reads the controller per call; it does not keep a
  session, capture bodies, or write rule files.
- `select_proxy` and `update_subscription` change network behavior. Obtain the
  user's authorization before calling them; there is no `confirm` flag in this
  surface.
- Outputs are redacted for secrets, cookies, `Authorization` values and
  subscription tokens. Kernel errors can still contain hostnames or node names;
  treat them as sensitive.
- No tool proxies arbitrary URLs, reads captured request/response bodies, or
  bypasses TLS. MITM records remain a separate, local-only feature; this MCP
  server does not expose them.
- The controller endpoint is loopback-only. Do not expose it through a LAN
  proxy; a remote client needs its own authenticated, encrypted tunnel.

## Verification

Host tests: `node --test test/ohos_mcp_server_test.cjs`.
Device chain: `mihomo/tools/device/90-mcp-device.ps1` (step `mcp-device` in
`run-all.ps1`) drives all 8 tools through the real kernel REST API.
