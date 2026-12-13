# Aquascope MCP Skill

Aquascope's MCP service exposes captured traffic and debugging-rule operations to AI assistants. This skill describes the **current HarmonyOS native backend** (`native-backend/src/mcp/`, `native-backend/src/runtime/native_backend.cpp` and `native-backend/src/runtime/editor.cpp`). Do not assume behavior from older desktop releases.

## Connection

- **HTTP endpoint**: while MCP is running, the MCP feature displays `http://127.0.0.1:<port>/mcp`. The default configurable port is **9127**. A port value of `0` asks the operating system for an ephemeral port; the displayed running port is then authoritative.
- **Bind address and authentication boundary**: `NativeBackend::StartMcp()` and `McpHttpServer::Start()` now permit only `127.0.0.1`; legacy `mcpBindAddress`/`0.0.0.0` preferences cannot expand the bind address. Bearer authentication with the persisted `nativeMcp.token` remains mandatory. A remote AI client must use a separately hardened, authenticated loopback forward/tunnel; do not expose the port through a general LAN proxy.
- **Port conflicts**: a fixed port conflict causes `mcp_bind_failed`; the backend does **not** automatically try another fixed port. Use the port shown in the app or choose another free port. If port `0` was configured, restarting can obtain a different ephemeral port.
- Configure/start/stop MCP in the app's MCP feature. The token can be viewed or rotated there. Clients must send `Authorization: Bearer <token>`; failed authentication is rate-limited after repeated failures. No extra bridge process is started.

Example client registration (supply the token through your client's secret/environment mechanism; never paste it into a shared file):

```sh
claude mcp add aquascope_native -s user --transport http \
  --header "Authorization: Bearer $AQUASCOPE_MCP_TOKEN" \
  "http://127.0.0.1:9127/mcp"
```

The loopback URL above works only when the AI client can reach the device's loopback namespace (for example, client and proxy runtime on the same host or an explicitly forwarded port). For a remote client, use the actual reachable address only after reviewing the bind/auth boundary above.

Prerequisites: Aquascope is running and MCP is enabled. Flow tools read the current in-memory capture index by default. `get_flow_detail`, `get_flow_body`, `get_flow_messages` and `search_flows` also accept an optional `historyId` (the archive `name`/stem reported by `list_histories`, its `.txt` file name, or its absolute `path`) to read one persisted archive; no extra tool was added. Archived records are addressed by `recordIndex`, not `recordId`, and have no stream frames. Ask the user to trigger the request again only if it is absent from both the live index and the saved archives.

## Tool surface

The service currently exposes **43 tools** and no separate read-only role. Tool metadata includes `destructive` and `confirmationRequired`. Production calls to remove/disable rules or hosts, change recording/system-proxy/SSL state, clear the session, send a new request, or replay a flow must include **`"confirm":true`** in their arguments; otherwise they fail with `confirmation_required`. This is an explicit tool-call gate, **not a human approval dialog**: the assistant must still obtain the user's authorization before setting `confirm:true`. Rule create/update operations do not require this flag.

- **Read/query**: `get_proxy_status`, `list_rules`, `get_rewrite_detail`, `get_script_detail`, `get_script_template`, `list_hosts`, `list_flows`, `search_flows`, `get_flow_detail`, `get_flow_body`, `get_flow_messages`, `list_histories`, `get_ssl_proxying_list`, `get_certificate_status`, `export_flow_curl`, `generate_code`.
- **Rules and state writes**: breakpoint/block/map-local/rewrite/script create/update/remove, host filters, replay/send request, favorites, `toggle_recording`, `set_system_proxy`, `enable_ssl_proxying`, and `clear_session`.

Call `get_proxy_status` first for reachability. Rule indices are zero-based within each category's `rules` array; get them from `list_rules` before `update_*` or `remove_*`.

## Recommended workflow and current limits

1. **List current flows**: `list_flows` returns newest-first summaries and accepts optional `offset` (default 0) and `limit` (default **200**, maximum 200). Explicit zero, negative or above-maximum limits return `invalid_limit`; an offset beyond the index returns `invalid_offset`. `total` is the live-index total; `matchedTotal`, `nextOffset` and `hasMore` describe the requested operation. It does not accept `history_id`.
   - Optional `method` (exact, non-empty) and `status` (exact integer 100–599) filters reuse the existing in-memory search predicate, but only over the newest **200** summaries. Filtered responses set `windowScoped:true`, report `windowSize`/`windowCapacity`, and set `windowLimited:true` only when older records exist outside that window. `total` remains the full index total while `matchedTotal` is only the match count in that window. `host` is not supported by the index and returns `host_filter_not_indexed` rather than being ignored. Invalid `method`/`status` values return `invalid_method`/`invalid_status`.
   - `list_histories` supports `offset` and `limit` (default 50) and returns archive `name`, `path`, `requestLength`, `fileSize`, `createTime` and index `generation`. Pass `name` or `path` back as `historyId` to the four tools above; `list_flows` itself remains live-index only. The identifier is resolved against the coordinator's history directory, so `..`, separators, drive letters and unknown ids fail with `invalid_history_id` / `history_not_found` / `history_path_outside_support` instead of touching neighbouring files.
2. **Locate**: `search_flows` searches **URL and HTTP method** among the same current-index batch of up to 200 records. Use `query` (not `keyword`), `offset`, `limit` and optional `nowMs`. It does not search request/response bodies or headers. Responses include `windowTotal`, `windowSize` and `windowLimited`; `total` remains the hit count within that 200-record input window. With `historyId`, it searches one whole archive instead (case-insensitive URL/method match) and returns `source:"history"`, `historyId`, `hits` keyed by `recordIndex`, `total` and `hasMore`; an unknown archive returns `history_not_found` rather than scanning the live index.
3. **Drill in**: `get_flow_detail` requires numeric `recordId` and returns the flow summary plus `protocol`, `reason`, `requestHeaders`, `responseHeaders` and `headersRedacted`. HTTP/2 pseudo-headers beginning with `:` are omitted from the MCP view. Header arrays are empty while `headersRedacted:true`; disabling content protection returns ordinary header name/value pairs, after which the production structured-output redactor still masks recognized sensitive names. Body bytes remain a separate `get_flow_body` operation. With the default **Protect captured content** enabled, `get_flow_body` and `get_flow_messages` fail with `raw_content_redacted`; `send_request` and `replay_flow` return status plus `bodyRedacted:true` instead of response bodies. If the user explicitly disables that protection in the MCP page:
   - `get_flow_body` accepts `recordId`, `direction` (`request` or `response`, default `response`), `offset` and `length`;
   - default page length is 4096 bytes and maximum is 65536;
   - result is **base64-encoded raw stored bytes**, even for binary content, so the caller must not log or persist it carelessly.
   - `get_flow_messages` reads in-memory stream frames with `recordId`, `start` and `count` (default 50). Frames may become unavailable after the record is released or the runtime restarts. With `historyId` it returns `frames_unavailable_for_history` instead of an empty frame list, because archives never persist stream frames.
   - **Archived reads**: with `historyId` and `recordIndex` (default 0), `get_flow_detail` returns `source:"history"`, `historyId`, `historyPath`, `recordIndex`, `method`, `url`, `status`, `reason`, `protocol`, `startedDateTime`, `requestHeaders`, `responseHeaders`, `headersRedacted` and `framesAvailable:false`; out-of-range/negative indexes return `record_not_found` / `invalid_record_index`. `get_flow_body` reads the HAR `postData`/`content` payload inline (base64 or plain text), decodes it and applies the same `direction`, `offset` and `length` (4096 default, 65536 max) contract, returning `totalBytes`, `base64` and `length`; absent payloads return `body_not_found`, bad base64 returns `body_decode_failed`. Both obey **Protect captured content** exactly as the live path: headers are empty with `headersRedacted:true` and bodies fail with `raw_content_redacted` while it is enabled.
4. **Reproduce/change**:
   - `replay_flow` takes `replayId` from the replay manager, **not** a capture `recordId` and requires `confirm:true`. `send_request` also requires `confirm:true`; it accepts `method`, `url`, `body` and a `headers` array of `{name,value}` and returns status, elapsed milliseconds and either body text (protection off) or `bodyRedacted:true`. `send_request` runs under the **public-only** egress scope: a loopback, private, link-local, multicast, reserved or cloud-metadata target fails with `blocked_address` before any connection is made. `replay_flow` is user-initiated and may still reach a host on the local network.
   - `export_flow_curl` and `generate_code` accept numeric `id` and reconstruct method, URL, ordinary request headers and the stored request-body prefix when content protection is **off**. `Content-Length` is omitted and `br` is removed from `Accept-Encoding` consistently for all three languages; HTTP/2 pseudo-headers are not emitted. Curl output uses `--data-raw` and shell-escapes single quotes; fetch uses header pairs to preserve duplicate names, while Python uses a requests header dictionary (duplicate names combined), and both use JSON string encoding. `generate_code` supports `curl`, `fetch` and `python`.
   - With content protection **on**, generated code omits captured headers and body (`headersIncluded:false`, `bodyStatus:"redacted"`) and URL userinfo/query-token values are scrubbed. Always inspect these flags before treating generated code as a faithful reproduction.
   - Request-body export is bounded to the first **65536 bytes**. `bodyStatus` is `included`, `truncated`, `binary_body_omitted`, `absent`, `body_meta_missing`, `read_failed` or `redacted`; binary/NUL/invalid-UTF-8 prefixes are omitted rather than emitted as malformed text, so use base64 body reads for them; responses also carry `bodyBytes`, `bodyTotalBytes`, `bodyLimitBytes` and `bodyTruncated`. A truncated or failed body means the generated request is not complete; use `get_flow_body` for authorized paginated access instead. Released or expired records return `request_expired`.
5. **Clean up**: disable or delete only the temporary rules you created. Record their indices and previous enabled state first; deleting an earlier index shifts subsequent indices.

## Rewrite rules

Rewrite is exposed through generic tools plus redirect helpers:

- `list_rules` returns `rewrites` as `{enabled, rules:[...]}`. Each summary contains its index. `get_rewrite_detail(index)` returns `url`, `type`, `enabled`, optional `method`, and the stored `operations` array (persisted internally as `items`).
- `create_rewrite(url, type?, name?, method?, enabled?, operations)` passes the operation objects into the rule. The interceptor accepts an operation type in either `type` or `op`, and operation fields either directly or under `values`; see `native-backend/src/interceptors/rewrite.cpp`.
- The backend does **not** infer a missing rule `type` from operations. Supply `requestUpdate`, `responseUpdate`, `requestReplace`, `responseReplace`, or `redirect` as supported by the app schema.
- `update_rewrite(index, ...)` currently updates only `url`, `name`, `method`, `enabled` and `target_url`. It does **not** replace `type` or the whole operations array, despite older documentation claiming that passing `operations` replaces all operations. To replace operations, remove the old rule and create the replacement, after confirming with the user.
- `create_redirect(url, target_url)` creates a rewrite containing a redirect operation. `update_redirect(index, target_url)` updates matching redirect operations only.
- `remove_rewrite_rule(index)` deletes one rule; `remove_rewrite_rule(enabled:false)` disables the rewrite category globally when `index` is absent.

Operation families include header edits, body replacement, URL/query edits, request-line replacement and response-status replacement. Request-side and response-side operations must match the selected rule type. Preserve the application's wildcard semantics (`*` expansion and escaped `?`) when constructing URLs; do not replace them with arbitrary regular-expression escaping unless the specific operation explicitly uses regex mode.

## Scripts

- `get_script_detail(index)` returns `name`, `urls`, `enabled`, `remoteUrl` and the stored `script` text. It does **not** fetch a remote URL or prove that the displayed script is the latest remote content.
- `list_rules` → `scripts` provides indices and summaries.
- `create_script(urls, name?, script?, remote_url?, enabled?)` accepts `urls` as either an array or comma-separated string. If `script` is omitted, the current backend stores an empty string rather than inserting the starter template; call `get_script_template` first if needed.
- `update_script(index, urls?, script?, name?, enabled?, remote_url?)` updates only supplied fields. `remove_script(index)` deletes one rule; `remove_script(enabled:false)` disables the script category.
- `remote_url` (serialized as `remoteUrl`) is persisted and returned by `get_script_detail`, but the current native rule engine does **not** fetch, cache or refresh it. Execution uses local `script` text or `scriptPath`; do not describe `remote_url` as a working update mechanism. On create/update it must be a credential-free `http`/`https` URL of at most 2048 characters without CR/LF; invalid values return `invalid_remote_url` and do not modify the rule.
- The script `File` API is restricted to relative paths under the support root and denies runtime preferences, CA/client-certificate key locations and transaction/MCP-audit files. `fetch` uses the shared HTTP client with the **public-only** egress scope: it accepts `http`/`https` only, refuses loopback, private (`10/8`, `172.16/12`, `192.168/16`, `100.64/10`), link-local, multicast, reserved and cloud-metadata addresses (checked on the resolved address, so decimal/IPv6-mapped literals fail too), caps the response body at 8 MiB, and bounds the whole exchange at 1.5 s. TLS verification cannot be turned off. It still is not a complete egress sandbox: a script may reach any public host, DNS may change between the check and the connect, and a 3xx response is returned as-is without following `Location`. URLs containing control characters or spaces, non-token methods, and header names/values that could inject request lines are rejected before connect (`invalid_url`/`invalid_method`/`invalid_header`). QuickJS has memory, stack and execution-time limits; captured history/body files and network access still require least-privilege handling.

## Host filter

- `list_hosts` returns whitelist/blacklist patterns and enabled state.
- `add_host(list, pattern)` and `remove_host(list, pattern)` use `list: "whitelist" | "blacklist"`; `set_hosts_enabled(list, enabled)` toggles one list.
- Patterns use the application's wildcard matching, for example `*.example.com`. Duplicate additions return `host_exists`.

## Privacy & security — current implementation

- **Structured MCP output**: while content protection is enabled (the default), the native production path recursively masks keys ending in `authorization`, `cookie`, `set-cookie`, `proxy-authorization`, `x-api-key`/`api-key`, `token`, `secret`, `password` and `private_key`, including `{name,value}` header pairs. URL userinfo in any JSON string is also masked. JSON numbers, booleans, arrays and nested objects retain their types.
- **Raw content**: body/frame reads are denied by default and active-request/replay bodies are omitted. This does not prove that arbitrary secrets inside URLs, rule values, scripts or tool errors can always be recognized. With protection disabled, the authorized MCP client can read raw stored bytes again.
- **HAR/history headers**: the real `WriteHarRecord` path applies a default Authorization/Cookie/Set-Cookie/Proxy-Authorization/X-Api-Key policy. It does not classify or replace arbitrary secrets inside base64 bodies, and other export formats or direct body-file copies are not automatically scrubbed.
- History, favorites, body stores and raw MQTT/WebSocket records can retain credentials or private content at rest. Treat every captured value as sensitive. Do not ask users to disable protections or paste production secrets into shared logs. Prefer summaries and avoid reading body pages unless the user explicitly authorizes it.
- `clear_session` is destructive and requires `{"confirm":true}`. Confirm with the user before calling it. It clears the current capture index/session through `AppServices::Clear`; it does **not** delete saved history archives or body files as a general-purpose history eraser.
- MCP audit records contain timestamp, tool name, success and destructive flag; they do not intentionally contain arguments, but tool errors from downstream storage should still be treated as potentially sensitive during future hardening.

## Known boundaries

- The live capture index has **no 1000-flow cap** in `query::CaptureIndex`: `order_` and `records_` grow until explicit clear or process/runtime teardown. Query windows are capped at 200 for summaries and 32 by default for ordinary index pages, but that is not an eviction limit. Unbounded live memory is a known risk.
- History selection is by `historyId` on the four read tools above; `list_flows` still only reads the live index, and archived records are never copied into it. `list_histories` reloads `histories.json` on every call, and archived reads reopen the archive file, so a deleted or rotated archive surfaces as `history_not_found` / `history_read_failed`. There is no small history-session LRU and no frame-level message history.
- h2c prior-knowledge traffic through CONNECT is transparently relayed and may appear only as one opaque CONNECT record; TLS HTTP/2 has per-stream parsing. This is a protocol boundary, not a request to invent per-stream h2c results.
- Tool results are JSON text inside MCP content; decode the response envelope and the nested `text` value before reading fields.
