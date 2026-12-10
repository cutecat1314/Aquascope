# MQTT over TLS capture

Aquascope normally decodes decrypted TLS data as HTTP. This fork selects MQTT
when the first client application bytes contain an MQTT `CONNECT` fixed header
and the `MQTT` or `MQIsdp` protocol name. Other connections continue through
the existing HTTP decoder. Selection does not depend on a hostname or port.

For MQTT, the proxy opens or reuses the upstream TLS connection, relays every
plaintext byte unchanged in both directions, and frames complete MQTT control
packets for display. TCP chunk boundaries can split or combine packets. Packets
larger than 4 MiB are still forwarded but are omitted from capture to limit
memory use. A parser error also disables capture for that connection while
relay continues.

Each MQTT connection appears once in the capture list. Its MQTT tab shows
client and server packets as a directed stream, similar to Aquascope's
WebSocket view. The packet cards show type, size, and, where available, topic,
packet ID, or CONNACK code. The preview shows the **original binary packet**
as text or hex. These are display records, not HTTP requests sent through
interceptors; MQTT packets do not always have a one-to-one request/response
relationship. The existing history/export system may include the raw packet
bytes, which can contain credentials or private content.
The current HarmonyOS native backend does **not** implement socket-to-process
identification or per-app icons for MQTT connections (no corresponding process
metadata is populated in the capture record). MQTT rows therefore do not claim
an owning application icon. Adding HarmonyOS process/bundle attribution would
require a separate platform integration and device verification.

This change does not alter certificate validation in client apps. The client
must accept Aquascope's generated certificate before its decrypted MQTT bytes
can reach the protocol selector. MQTT over WebSocket and unencrypted MQTT are
outside this TLS path.

## Verification

Use the current native/HarmonyOS entry points:

```powershell
# Full native and HAP acceptance gate (not -HostOnly).
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1

# Host-side protocol coverage only: STREAMS.core (MQTT parser/framing) and
# PRODUCTION.protocol (MQTT bytes relayed through a CONNECT tunnel).
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_ohos_native.ps1 -Mode Host
```

For a separately authorized running instance, the manual smoke tool is still:

```sh
python3 tool/mqtt_proxy_smoke.py --proxy-host DEVICE_IP --bind-host HOST_IP --proxy-port 9099
```

The smoke test runs temporary local TLS servers, then checks MQTT
CONNECT/CONNACK, PINGREQ/PINGRESP, SUBSCRIBE/SUBACK, incoming PUBLISH, and an
ordinary HTTPS request through the same Aquascope instance. The proxy must be
running and reachable from the computer on its configured port (default 9099),
and the host must trust neither the test certificate nor expose the proxy to an
untrusted network. This external smoke test is not part of the host CTest count
and does not replace on-device VPN/certificate verification.
