#!/usr/bin/env python3
"""Generate deterministic compatibility fixtures for the native backend.

All fixtures are derived from controlled inputs; no user production data,
private keys or signing material is read or written.
"""

from __future__ import annotations

import argparse
import base64
import gzip
import hashlib
import json
import tempfile
import urllib.parse
from pathlib import Path

HERE = Path(__file__).resolve().parent
INPUTS = HERE / "inputs"
EXPECTED = HERE / "expected"
CONTRACTS = HERE.parents[2] / "contracts"

FIXED_EPOCH_MS = 1767225600000
FIXED_TIME = "2026-01-01T00:00:00.000Z"


def dump(path: Path, payload) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(payload, (dict, list)):
        text = json.dumps(payload, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
        path.write_text(text, encoding="utf-8")
    elif isinstance(payload, bytes):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(payload)
    else:
        path.write_text(str(payload), encoding="utf-8")


def sha256_of(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def proxy_defaults() -> dict:
    data = json.loads((CONTRACTS / "defaults.json").read_text(encoding="utf-8"))
    values = {}
    for item in data["defaults"]:
        if item["scope"] == "proxy":
            values[item["field"]] = item["value"]
    return values


def build_config() -> None:
    defaults = proxy_defaults()
    dump(INPUTS / "config" / "missing_fields.cnf", {"port": 9099})
    dump(
        EXPECTED / "config" / "missing_fields.expected.json",
        {
            "semantics": "missing fields take legacy defaults; unknown fields are preserved",
            "port": 9099,
            "historyCacheTime": defaults["historyCacheTime"],
            "enableSocks5": defaults["enableSocks5"],
            "enabledHttp2": defaults["enabledHttp2"],
        },
    )

    dump(
        INPUTS / "config" / "unknown_fields.cnf",
        {"port": 8080, "future_flag": True, "nested": {"x": [1, 2, 3]}},
    )
    dump(
        EXPECTED / "config" / "unknown_fields.expected.json",
        {
            "port": 8080,
            "future_flag": True,
            "nested": {"x": [1, 2, 3]},
            "unknown_policy": "preserve on read-modify-write",
        },
    )

    dump(INPUTS / "config" / "corrupt.cnf", "{ this is not json ")
    dump(
        EXPECTED / "config" / "corrupt.expected.json",
        {
            "behavior": "report and keep original file",
            "must_not": "silently overwrite with defaults",
        },
    )


RULES = {
    "rewrite": {
        "enabled": True,
        "name": "rewrite-sample",
        "url": "https://example.test/*",
        "type": "requestUpdate",
        "rewritePath": "rewrite/sample.json",
    },
    "map": {
        "enabled": True,
        "name": "map-sample",
        "url": "https://api.test/v1/*",
        "type": "local",
        "itemPath": "request_map/sample.json",
    },
    "scripts": {
        "enabled": True,
        "name": "sample",
        "url": "https://script.test/*",
        "scriptPath": "scripts/sample.js",
    },
    "block": {
        "enabled": True,
        "url": "https://blocked.test/*",
        "type": "blockRequest",
    },
    "breakpoint": {
        "enabled": True,
        "name": "breakpoint-sample",
        "url": "^https://api.test/.*$",
        "interceptRequest": True,
        "interceptResponse": True,
        "method": "get",
    },
    "crypto": {
        "enabled": True,
        "name": "crypto-sample",
        "urlPattern": "https://crypto.test/.*",
        "field": "data",
        "config": {
            "key": "0011223344556677",
            "iv": "",
            "ivSource": "manual",
            "ivPrefixLength": 16,
            "mode": "ECB",
            "padding": "PKCS7",
            "keyLength": 128,
        },
    },
    "hosts": {
        "id": "hosts-sample",
        "enabled": True,
        "isFolder": False,
        "parent": None,
        "host": "api.test",
        "toAddress": "127.0.0.1",
    },
    "environment": {
        "id": "env-sample",
        "name": "dev",
        "isGlobal": False,
        "variables": [{"key": "base", "value": "https://dev.test", "enabled": True}],
    },
}


def normalize_config(raw, proxy_pass_domains, is_desktop=False):
    def as_bool(value, fallback):
        return value if isinstance(value, bool) else fallback

    def host_list(source, default_enabled, default_patterns):
        if source is None:
            patterns = list(default_patterns)
            enabled = default_enabled
        else:
            raw_list = source.get("list")
            patterns = [item for item in raw_list if isinstance(item, str)] if isinstance(raw_list, list) else []
            enabled = source.get("enabled") is True
        return {"list": patterns, "enabled": enabled}

    external = raw.get("externalProxy")
    if isinstance(external, dict):
        external_normalized = {
            "enabled": external.get("enabled") is True,
            "capturePacket": as_bool(external.get("capturePacket"), True),
            "host": external.get("host") if isinstance(external.get("host"), str) else "127.0.0.1",
            "port": external.get("port") if isinstance(external.get("port"), int) and not isinstance(external.get("port"), bool) else None,
            "username": external.get("username") if isinstance(external.get("username"), str) else None,
            "password": external.get("password") if isinstance(external.get("password"), str) else None,
        }
    else:
        external_normalized = None

    port = raw.get("port")
    if not isinstance(port, int) or isinstance(port, bool):
        port = 9099

    app_whitelist = raw.get("appWhitelist")
    app_whitelist = [item for item in app_whitelist if isinstance(item, str)] if isinstance(app_whitelist, list) else []
    app_blacklist = raw.get("appBlacklist")
    if isinstance(app_blacklist, list):
        app_blacklist = [item for item in app_blacklist if isinstance(item, str)]
    else:
        app_blacklist = None

    if "enableSystemProxy" in raw:
        system_proxy = as_bool(raw.get("enableSystemProxy"), True)
    elif "enableDesktop" in raw:
        system_proxy = as_bool(raw.get("enableDesktop"), True)
    else:
        system_proxy = True

    pass_domains = raw.get("proxyPassDomains")
    if not isinstance(pass_domains, str):
        pass_domains = proxy_pass_domains

    return {
        "port": port,
        "enableSsl": raw.get("enableSsl") is True,
        "startup": as_bool(raw.get("startup"), is_desktop),
        "enableSystemProxy": system_proxy,
        "enableSocks5": as_bool(raw.get("enableSocks5"), True),
        "proxyPassDomains": pass_domains,
        "externalProxy": external_normalized,
        "appWhitelist": app_whitelist,
        "appWhitelistEnabled": as_bool(raw.get("appWhitelistEnabled"), True),
        "appBlacklist": app_blacklist,
        "historyCacheTime": raw.get("historyCacheTime") if isinstance(raw.get("historyCacheTime"), int) and not isinstance(raw.get("historyCacheTime"), bool) else 0,
        "enabledHttp2": as_bool(raw.get("enabledHttp2"), False),
        "whitelist": host_list(raw.get("whitelist"), False, []),
        "blacklist": host_list(raw.get("blacklist"), True, [".*.apple.com", ".*.icloud.com"]),
    }


def build_config_normalized() -> None:
    proxy_pass_domains = "localhost,127.0.0.1"
    for name in ("missing_fields", "unknown_fields"):
        raw = json.loads((INPUTS / "config" / f"{name}.cnf").read_text(encoding="utf-8"))
        normalized = normalize_config(raw, proxy_pass_domains)
        compact = json.dumps(normalized, ensure_ascii=False, separators=(",", ":"))
        path = EXPECTED / "config" / f"{name.split('_')[0]}.normalized.json"
        path.write_text(compact + "\n", encoding="utf-8")


def build_rules() -> None:
    for name, payload in RULES.items():
        item = dict(payload)
        item["__unknown"] = "drop-me"
        dump(INPUTS / "rules" / f"{name}.json", item)
        dump(
            EXPECTED / "rules" / f"{name}.expected.json",
            {
                "schema_status": "verified-by-manager-roundtrip",
                "source_keys": sorted(key for key in item if key != "__unknown"),
                "drops_unknown_keys": True,
            },
        )


def build_bodies() -> None:
    raw = bytes(range(256)) * 1000
    dump(INPUTS / "bodies" / "raw.bin", raw)
    dump(EXPECTED / "bodies" / "raw.sha256", sha256_of(INPUTS / "bodies" / "raw.bin"))

    compressed = gzip.compress(raw, compresslevel=6, mtime=0)
    dump(INPUTS / "bodies" / "raw.gzip.bin", compressed)
    dump(
        EXPECTED / "bodies" / "raw.gzip.json",
        {
            "decoded_sha256": sha256_of(INPUTS / "bodies" / "raw.bin"),
            "compressed_sha256": sha256_of(INPUTS / "bodies" / "raw.gzip.bin"),
            "encoding": "gzip",
        },
    )

    har = {
        "log": {
            "version": "1.2",
            "creator": {"name": "aquascope", "version": "test"},
            "entries": [
                {
                    "startedDateTime": FIXED_TIME,
                    "time": 12,
                    "request": {
                        "method": "GET",
                        "url": "https://multivalue.test/api?x=1",
                        "httpVersion": "HTTP/2",
                        "headers": [
                            {"name": "set-cookie", "value": "a=1"},
                            {"name": "set-cookie", "value": "b=2"},
                            {"name": "accept", "value": "*/*"},
                        ],
                        "queryString": [{"name": "x", "value": "1"}],
                        "headersSize": -1,
                        "bodySize": 0,
                    },
                    "response": {
                        "status": 200,
                        "statusText": "OK",
                        "httpVersion": "HTTP/2",
                        "headers": [
                            {"name": "content-type", "value": "application/octet-stream"},
                        ],
                        "content": {
                            "size": len(raw),
                            "mimeType": "application/octet-stream",
                            "text": base64.b64encode(raw).decode("ascii"),
                            "encoding": "base64",
                        },
                        "redirectURL": "",
                        "headersSize": -1,
                        "bodySize": len(raw),
                    },
                    "cache": {},
                    "timings": {"send": 1, "wait": 10, "receive": 1},
                }
            ],
        }
    }
    dump(INPUTS / "har" / "multivalue.har", har)
    dump(
        EXPECTED / "har" / "multivalue.expected.json",
        {
            "set_cookie_count": 2,
            "body_sha256": sha256_of(INPUTS / "bodies" / "raw.bin"),
            "body_encoding": "base64",
            "order_matters": True,
        },
    )

    frames = {
        "direction": "received",
        "protocol": "websocket",
        "startedAt": FIXED_TIME,
        "messages": [],
    }
    for index in range(201):
        payload = (f"frame-{index:03d}-".encode() + b"w" * 6000)
        frames["messages"].append(
            {
                "index": index,
                "direction": "received" if index % 2 == 0 else "sent",
                "opcode": 1,
                "timestamp": FIXED_TIME,
                "byteLength": len(payload),
                "payloadBase64": base64.b64encode(payload).decode("ascii"),
            }
        )
    dump(INPUTS / "frames" / "websocket.json", frames)
    dump(
        EXPECTED / "frames" / "websocket.expected.json",
        {
            "frame_count": len(frames["messages"]),
            "total_bytes": sum(m["byteLength"] for m in frames["messages"]),
            "favorite_trim": {"max_frames": 200, "max_payload_bytes": 1024 * 1024},
        },
    )

    sse_lines = []
    for index in range(200):
        sse_lines.append(f"id: {index}\ndata: chunk-{index:03d}\n\n")
    dump(INPUTS / "frames" / "sse.txt", "".join(sse_lines))
    dump(
        EXPECTED / "frames" / "sse.expected.json",
        {"event_count": 200, "incremental": True},
    )

    large = b"L" * (5 * 1024 * 1024)
    dump(INPUTS / "frames" / "large_frame.bin", large)
    dump(
        EXPECTED / "frames" / "large_frame.expected.json",
        {
            "raw_bytes": len(large),
            "sha256": sha256_of(INPUTS / "frames" / "large_frame.bin"),
            "exceeds_message_limit": True,
            "must_stream": True,
        },
    )


def build_favorites() -> None:
    messages = []
    for index in range(250):
        messages.append(
            {
                "index": index,
                "direction": "received",
                "timestamp": FIXED_TIME,
                "data": base64.b64encode(b"f" * 6000).decode("ascii"),
            }
        )
    payload = {
        "version": 1,
        "list": [
            {
                "id": "favorite-1",
                "name": "trim-check",
                "createdAt": FIXED_TIME,
                "requestId": "req-1",
                "messages": messages,
            }
        ],
    }
    dump(INPUTS / "favorites" / "favorites.json", payload)
    dump(
        EXPECTED / "favorites" / "favorites.expected.json",
        {
            "input_message_count": 250,
            "favorite_trim": {"max_frames": 200, "max_payload_bytes": 1024 * 1024},
            "active_capture_must_not_trim": True,
        },
    )


def build_scripts() -> None:
    dump(
        INPUTS / "scripts" / "sample.js",
        "// controlled fixture\n"
        "globalThis.__fixture = { name: 'sample', calls: 0 };\n"
        "function onRequest(request) {\n"
        "  globalThis.__fixture.calls += 1;\n"
        "  return request;\n"
        "}\n",
    )
    dump(
        INPUTS / "scripts" / "script.json",
        {"enabled": True, "list": [{"name": "sample", "path": "scripts/sample.js"}]},
    )
    dump(
        EXPECTED / "scripts" / "sample.expected.json",
        {"exports": ["onRequest"], "runs_without_modification": True},
    )


TOOL_INPUTS = {
    "json.format": '{"b":1,"a":[2,3]}',
    "json.minify": '{"a": 1, "b": [2, 3]}',
    "url.encode": "a b/c?d=e&f",
    "url.decode": "a%20b%2Fc%3Fd%3De%26f",
    "base64.encode": "aquascope-fixture",
    "base64.decode": base64.b64encode(b"aquascope-fixture").decode("ascii"),
    "hex.encode": "proxy",
    "hex.decode": "70 72 6f 78 79",
    "hash.md5": "aquascope",
    "hash.sha256": "aquascope",
    "time.seconds": "1767225600",
    "time.milliseconds": "1767225600000",
    "time.now": "fixed-by-fixture",
}


def build_tools() -> None:
    ops = {}
    ops["json.format"] = json.dumps(json.loads(TOOL_INPUTS["json.format"]), indent=2)
    ops["json.minify"] = json.dumps(json.loads(TOOL_INPUTS["json.minify"]), separators=(",", ":"))
    ops["url.encode"] = urllib.parse.quote(TOOL_INPUTS["url.encode"], safe="-_.!~*'()")
    ops["url.decode"] = urllib.parse.unquote(TOOL_INPUTS["url.decode"])
    ops["base64.encode"] = base64.b64encode(TOOL_INPUTS["base64.encode"].encode()).decode()
    ops["base64.decode"] = base64.b64decode(TOOL_INPUTS["base64.decode"]).decode()
    ops["hex.encode"] = " ".join(f"{b:02x}" for b in TOOL_INPUTS["hex.encode"].encode())
    ops["hex.decode"] = bytes.fromhex(TOOL_INPUTS["hex.decode"].replace(" ", "")).decode()
    ops["hash.md5"] = hashlib.md5(b"aquascope").hexdigest()
    ops["hash.sha256"] = hashlib.sha256(b"aquascope").hexdigest()
    ops["time.seconds"] = FIXED_TIME
    ops["time.milliseconds"] = FIXED_TIME
    ops["time.now"] = "<iso8601-utc>"

    dump(INPUTS / "tools" / "operations.json", TOOL_INPUTS)
    dump(
        EXPECTED / "tools" / "operations.expected.json",
        {
            "results": ops,
            "nondeterministic": ["time.now"],
            "limits": {"input_bytes": 64 * 1024, "output_bytes": 512 * 1024},
        },
    )


LIST_IDENTIFIER = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIGxpc3Qu"


def build_prefs() -> None:
    items = ["a", "b", "中文", "a\"b", "line\nbreak"]
    json_text = json.dumps(items, ensure_ascii=False, separators=(",", ":"))
    encoded = LIST_IDENTIFIER + base64.b64encode(json_text.encode("utf-8")).decode("ascii")
    dump(INPUTS / "prefs" / "string_list.txt", encoded + "\n" + json_text + "\n")
    dump(
        EXPECTED / "prefs" / "string_list.expected.json",
        {
            "identifier": LIST_IDENTIFIER,
            "count": len(items),
            "json": json_text,
            "prefix": "flutter.",
            "physical_key_example": "flutter.cert_install_skip",
        },
    )


def generate() -> None:
    for directory in (INPUTS, EXPECTED):
        if directory.exists():
            for path in sorted(directory.rglob("*"), reverse=True):
                if path.is_file():
                    path.unlink()
                elif path.is_dir() and not any(path.iterdir()):
                    path.rmdir()
    build_config()
    build_config_normalized()
    build_rules()
    build_bodies()
    build_favorites()
    build_scripts()
    build_tools()
    build_prefs()
    import generate_rulesets

    # The ruleset generator keeps its own module globals; point them at the
    # same roots so --check can generate into a scratch directory.
    generate_rulesets.INPUTS = INPUTS
    generate_rulesets.EXPECTED = EXPECTED
    generate_rulesets.build_rulesets()


def fixture_snapshot(root: Path) -> dict:
    """Hash the committed inputs/ and expected/ trees under ``root``."""
    result = {}
    for name in ("inputs", "expected"):
        base = root / name
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if path.is_file():
                key = name + "/" + path.relative_to(base).as_posix()
                result[key] = sha256_of(path)
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()

    if args.check:
        # Generate into a scratch directory so a failing check never damages
        # the working tree and never mass-deletes committed fixtures.
        global INPUTS, EXPECTED
        before = fixture_snapshot(HERE)
        saved = (INPUTS, EXPECTED)
        with tempfile.TemporaryDirectory() as scratch:
            INPUTS = Path(scratch) / "inputs"
            EXPECTED = Path(scratch) / "expected"
            try:
                generate()
                after = fixture_snapshot(Path(scratch))
            finally:
                INPUTS, EXPECTED = saved
        if before != after:
            changed = sorted(set(before) ^ set(after)) + sorted(
                key for key in before if after.get(key) != before[key]
            )
            print("fixtures are not reproducible: " + ", ".join(changed[:10]))
            return 1
        print(f"fixtures reproducible ({len(after)} files)")
        return 0

    generate()
    print(f"generated {len(fixture_snapshot(HERE))} fixture files")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())