import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
INPUTS = HERE / "inputs"
EXPECTED = HERE / "expected"

RULESETS = {
    "rewrite": {
        "layout": "set",
        "items_key": "list",
        "required": ["url", "type"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "name": "r1",
                    "enabled": True,
                    "url": "https://example.test/*",
                    "type": "requestUpdate",
                    "rewritePath": "rewrite/abc.json",
                }
            ],
            "__unknown": "drop-me",
        },
    },
    "map": {
        "layout": "set",
        "items_key": "list",
        "required": ["url", "type"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "name": "m1",
                    "enabled": True,
                    "url": "https://api.test/v1/*",
                    "type": "local",
                    "itemPath": "request_map/abc.json",
                }
            ],
        },
    },
    "scripts": {
        "layout": "set",
        "items_key": "list",
        "required": ["scriptPath"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "enabled": True,
                    "name": "sample",
                    "url": "https://script.test/*",
                    "scriptPath": "scripts/sample.js",
                }
            ],
        },
    },
    "block": {
        "layout": "set",
        "items_key": "list",
        "required": ["url", "type"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {"enabled": True, "url": "https://blocked.test/*", "type": "blockRequest"},
                {"enabled": True, "type": "blockRequest"},
            ],
        },
    },
    "breakpoint": {
        "layout": "set",
        "items_key": "list",
        "required": ["url"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "enabled": True,
                    "name": "bp",
                    "url": "^https://api.test/.*$",
                    "interceptRequest": True,
                    "interceptResponse": True,
                }
            ],
        },
    },
    "crypto": {
        "layout": "set",
        "items_key": "list",
        "required": ["name", "urlPattern"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "name": "crypto-sample",
                    "urlPattern": "https://crypto.test/.*",
                    "field": "data",
                    "enabled": True,
                    "config": {
                        "key": "0011223344556677",
                        "iv": "",
                        "ivSource": "manual",
                        "ivPrefixLength": 16,
                        "mode": "ECB",
                        "padding": "PKCS7",
                        "keyLength": 128,
                    },
                }
            ],
        },
    },
    "hosts": {
        "layout": "set",
        "items_key": "list",
        "required": ["host"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "id": "hosts-1",
                    "host": "api.test",
                    "toAddress": "127.0.0.1",
                    "enabled": True,
                    "parent": None,
                    "isFolder": False,
                }
            ],
        },
    },
    "environment": {
        "layout": "set",
        "items_key": "list",
        "required": ["id", "name"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "id": "env-1",
                    "name": "dev",
                    "isGlobal": False,
                    "variables": [{"key": "base", "value": "https://dev.test", "enabled": True}],
                }
            ],
        },
    },
    "network_condition": {
        "layout": "set",
        "items_key": "rules",
        "required": ["url", "profileId"],
        "extras": ["customProfiles"],
        "doc": {
            "enabled": False,
            "rules": [
                {
                    "enabled": True,
                    "url": "https://slow.test/*",
                    "profileId": "profile-1",
                }
            ],
            "customProfiles": [
                {
                    "id": "profile-1",
                    "name": "slow-3g",
                    "uploadKbps": 384,
                    "downloadKbps": 384,
                    "latencyMs": 200,
                    "packetLossPercent": 0,
                }
            ],
        },
    },
    "client_certificates": {
        "layout": "set",
        "items_key": "list",
        "required": ["id", "host"],
        "extras": [],
        "doc": {
            "enabled": True,
            "list": [
                {
                    "id": "c1",
                    "host": "mtls.test",
                    "name": "client",
                    "enabled": True,
                    "certName": "CN=Aquascope Test Client",
                    "notAfter": 1798761600000,
                }
            ],
        },
    },
    "report_servers": {
        "layout": "list",
        "items_key": "",
        "required": ["name", "serverUrl"],
        "extras": [],
        "doc": [
            {
                "name": "report",
                "matchUrl": "*",
                "serverUrl": "https://report.test",
                "enabled": True,
                "compression": "none",
                "splitReport": False,
            }
        ],
    },
}


def normalize_rule_doc(raw, layout, items_key, required, extras):
    if layout == "list":
        if not isinstance(raw, list):
            raise ValueError("expected list")
        items = raw
        enabled = True
    else:
        if not isinstance(raw, dict):
            raise ValueError("expected object")
        items = raw.get(items_key, [])
        if not isinstance(items, list):
            raise ValueError("items not list")
        enabled = raw.get("enabled") is True

    accepted = []
    issues = []
    for index, item in enumerate(items):
        valid = isinstance(item, dict) and all(
            isinstance(item.get(field), str) and item.get(field) != ""
            for field in required
        )
        if valid:
            accepted.append(item)
        else:
            issues.append({"index": index, "code": "invalid_item" if not isinstance(item, dict) else "missing_field"})

    if layout == "list":
        normalized = accepted
        unknown = []
    else:
        normalized = {"enabled": enabled, items_key: accepted}
        for key in extras:
            normalized[key] = raw.get(key, [])
        known = {"enabled", items_key, *extras}
        unknown = [key for key in raw if key not in known]
    return normalized, issues, unknown


def build_rulesets() -> None:
    for name, spec in RULESETS.items():
        compact = json.dumps(spec["doc"], ensure_ascii=False, separators=(",", ":"))
        (INPUTS / "rulesets" / f"{name}.json").parent.mkdir(parents=True, exist_ok=True)
        (INPUTS / "rulesets" / f"{name}.json").write_text(compact + "\n", encoding="utf-8")
        normalized, issues, unknown = normalize_rule_doc(
            spec["doc"], spec["layout"], spec["items_key"], spec["required"], spec["extras"]
        )
        expected_compact = json.dumps(normalized, ensure_ascii=False, separators=(",", ":"))
        (EXPECTED / "rulesets" / f"{name}.normalized.json").parent.mkdir(parents=True, exist_ok=True)
        (EXPECTED / "rulesets" / f"{name}.normalized.json").write_text(
            expected_compact + "\n", encoding="utf-8"
        )
        meta = {"issues": issues, "unknown_keys": unknown, "layout": spec["layout"]}
        (EXPECTED / "rulesets" / f"{name}.meta.json").write_text(
            json.dumps(meta, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
        )


if __name__ == "__main__":
    build_rulesets()
    print("ruleset fixtures written")