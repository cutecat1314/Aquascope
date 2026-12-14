#!/usr/bin/env python3
"""Repeatable, privacy-preserving device acceptance entry point.

This tool records acceptance evidence; it does not turn host tests or HAP build
results into device passes. Without an authorized device every selected case is
``blocked``. ``--dry-run`` validates selection/evidence/cleanup planning without
running hdc or changing device state.

Actual automated mutation is intentionally limited to the MCP temporary map
rule used by case 5.4 and read-only/auth probes in case 5.14. Other cases are
semi-automated or manual because TUN, system certificate trust, system save
panels, background policy and UI gestures require explicit human/device
authorization.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import http.client
import json
import os
from contextlib import ExitStack
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_BUNDLE = "com.aquascope.app"
SENSITIVE_RE = re.compile(
    r"(?i)(authorization|cookie|set-cookie|token|password|private[_ -]?key|"
    r"begin [a-z ]*private key|bearer\s+)[^\s,;\"]*")

# id, title, feasibility, preconditions, manual steps, pass criteria,
# inconclusive criteria, cleanup. Keep this in sync with
# docs/ohos-device-acceptance-matrix.md.
CASES: list[dict[str, Any]] = [
    {
        "id": "5.1", "title": "VPN/API 启停与快速重启", "kind": "semi",
        "preconditions": "已签名测试包；用户授权 VPN；停留在首页；记录当前 VPN 状态。",
        "steps": "连续执行启动→停止→启动；在一次启动中立刻切后台再回前台；记录状态文件、vpn-tun 和错误码。",
        "pass": "每次状态与系统 VPN 图标一致；无残留 tun；启动命令在约定时间内完成；无崩溃；恢复到测试前状态。",
        "inconclusive": "用户手动切换/停止 VPN、系统授权弹窗未完成、设备被其他 VPN 占用或 hdc 断连。",
        "cleanup": "停止本次启动的会话；只有测试前为运行状态时才恢复运行。",
    },
    {
        "id": "5.2", "title": "TUN 转发与字节一致性", "kind": "semi",
        "preconditions": "测试源站经 USB reverse 可达；明确区分经 TUN 与经 HTTP 代理的路径；准备 1 KiB、1 MiB 二进制样本。",
        "steps": "浏览器或测试客户端访问固定 HTTP/HTTPS 路径；上传和下载各至少一次；比对线路、正文存储与导出哈希。",
        "pass": "状态码/响应头符合预期；发送、接收、getBody、导出 SHA-256 一致；索引记录不是只有 CONNECT（TLS h2 应有逐流记录）。",
        "inconclusive": "域名/DNS 或外部源站故障、用户切换网络、请求未经过 TUN、测试客户端绕过 VPN。",
        "cleanup": "移除本次端口转发、临时源站和测试规则；保留用户原有 VPN 状态。",
    },
    {
        "id": "5.3", "title": "CA 安装、信任与 mTLS", "kind": "manual",
        "preconditions": "用户在系统设置中手动安装/信任测试 CA；准备仅用于测试的站点与客户端证书；不得导出真实私钥到报告。",
        "steps": "分别验证未信任时失败、信任后浏览器成功、客户端证书选择/取消、证书导入/导出面板。",
        "pass": "信任状态与浏览器结果一致；证书页状态正确；取消不改变现有 CA；mTLS 成功/失败原因可见且不泄露私钥。",
        "inconclusive": "用户跳过系统证书警告、系统策略禁止安装、测试站点不可用或无法确认实际使用的证书。",
        "cleanup": "删除仅为测试安装的 CA/客户端证书（需用户确认）；恢复原代理/VPN 设置。",
    },
    {
        "id": "5.4", "title": "拦截规则与合成响应", "kind": "auto",
        "preconditions": "MCP 已启动；知道本机转发端口；用户授权临时 map-local 规则；测试 URL 唯一。",
        "steps": "记录 map 全局 enabled；创建唯一临时规则；发送请求；断言状态码/正文/索引；finally 删除规则并恢复 enabled。",
        "pass": "响应为设定的 209 与固定正文；索引可见；清理后规则数量和全局 enabled 恢复；审计无 token/正文。",
        "inconclusive": "MCP 端口转发失败、设备休眠、用户修改同一规则集或测试前已有同名临时规则。",
        "cleanup": "按创建返回的 index 删除；恢复原 enabled；若索引漂移则按唯一测试 URL 定位，禁止清空全部规则。",
    },
    {
        "id": "5.5", "title": "断点拦截、修改、放行、丢弃与取消", "kind": "manual",
        "preconditions": "测试请求可重复；用户准备在断点页面操作；设置较短超时避免永久挂起。",
        "steps": "分别触发请求/响应断点；修改 URL、头、正文；放行、丢弃、取消各一次；验证超时与迟到决定。",
        "pass": "只有明确放行的请求到达源站；修改在线路与抓包中一致；丢弃/取消有明确结果；迟到决定不影响新请求。",
        "inconclusive": "用户未在超时前操作、页面被系统回收、外部网络中断或无法区分旧/新请求。",
        "cleanup": "恢复断点全局开关；丢弃本次 pending 项；不删除用户已有断点规则。",
    },
    {
        "id": "5.6", "title": "VPN 后台、系统取消与恢复", "kind": "manual",
        "preconditions": "保持测试 VPN 不被人为切换；记录开始时间、系统版本和后台任务策略；准备 10 分钟以上采样。",
        "steps": "退到桌面并定期请求固定 /ping；记录进程、扩展、状态文件和系统取消；分别测试正常返回与用户手动取消。",
        "pass": "在声明的后台窗口内服务连续；系统取消后 VPN/状态一致且流量不会进入失效隧道；恢复动作可用。",
        "inconclusive": "用户手动停止/切换 VPN、清理后台、重启设备、省电策略干预或 USB 断连；该段必须标记 inconclusive，不能算通过或失败。",
        "cleanup": "结束采样进程；移除转发；按用户意愿保留或停止 VPN。",
    },
    {
        "id": "5.7", "title": "详情、分页、HEX/TEXT 与流帧", "kind": "semi",
        "preconditions": "已有 HTTP、二进制、WebSocket、SSE/MQTT 测试记录；详情页可打开。",
        "steps": "切换 headers/body/tree/messages、TEXT/HEX、offset 翻页；离开页面后再进入；检查旧请求迟到响应。",
        "pass": "元数据与正文一致；页边界和截断提示正确；旧请求不覆盖新详情；无永久 loading 或原始错误码直出。",
        "inconclusive": "测试记录被用户清空、无法定位唯一请求、字体/屏幕导致控件不可见或系统终止页面。",
        "cleanup": "关闭详情页；不删除用户记录；释放仅用于测试的 body/frame 引用。",
    },
    {
        "id": "5.10", "title": "HAR/zip/正文导出与系统保存面板", "kind": "manual",
        "preconditions": "准备含已知合成敏感头的测试记录；用户操作保存/取消面板；确认导出目录。",
        "steps": "分别导出 HAR、正文、zip（若 UI 提供）；在系统面板选择保存/取消；核对文件存在、哈希、脱敏和临时文件清理。",
        "pass": "保存成功的文件可解析且字节正确；取消不产生成功提示/残留暂存；HAR 敏感头和 URL userinfo 已遮蔽；无令牌/私钥进入证据。",
        "inconclusive": "用户无法操作面板、系统文件选择器超时、存储位置不可访问或无法取得导出文件。",
        "cleanup": "删除本次导出的临时副本（经用户确认）；保留用户选择的目标文件。",
    },
    {
        "id": "5.13", "title": "工具箱、脚本与二维码/分享", "kind": "semi",
        "preconditions": "准备无真实秘密的输入；QuickJS 测试脚本不含外网依赖；分享目标可由用户识别。",
        "steps": "运行 JSON/编码/AES/时间等代表工具；执行脚本正常/超时/取消；打开二维码与系统分享并取消。",
        "pass": "输出与固定向量一致；超时/取消有反馈且可再次运行；分享内容正确；脚本不能读取受保护的偏好/证书路径。",
        "inconclusive": "用户取消分享、目标应用不可用、系统面板失败或输入被输入法自动改写。",
        "cleanup": "清除测试输入和临时脚本；不删除用户已有脚本。",
    },
    {
        "id": "5.14", "title": "MCP、鉴权、确认与远程边界", "kind": "semi",
        "preconditions": "MCP 仅 loopback；通过 hdc fport 或受控转发访问；token 只保存在进程内存；使用合成参数。",
        "steps": "验证无 token 401、错误 token 限流、tools/list=45；无 confirm 的 send_request/clear_session 被拒绝；默认 body 读取被拒绝；审计不含 token/参数。",
        "pass": "鉴权和确认生效；工具数量不变；敏感结果被遮蔽；loopback 之外不可直接访问；remote_url 的 https/public-only 拉取与缓存只在真机网络下另行核对。",
        "inconclusive": "端口转发断开、设备休眠、token 无法由授权测试者取得或网络策略阻止反向连接。",
        "cleanup": "移除 fport；不轮换用户 token（除非用户明确要求）；不执行 clear_session。",
    },
    {
        "id": "5.16", "title": "旧偏好/历史升级与兼容迁移", "kind": "manual",
        "preconditions": "准备可恢复的测试数据副本，含旧 flutter. 键前缀、StringList 编码、旧历史/规则；不得在唯一生产数据上试验。",
        "steps": "覆盖安装并启动；核对配置、规则、历史、收藏；再导出/重启；必要时回退到备份。",
        "pass": "22 个存储路径语义不变；旧偏好与 StringList 可读；未知字段不丢失；无数据删除/重置；升级后新写入可再次读取。",
        "inconclusive": "没有安全备份、签名不同导致无法覆盖安装、系统拒绝降级/恢复或测试数据来源不明。",
        "cleanup": "恢复用户原有数据（仅在用户确认后）；删除测试副本和导出证据中的敏感正文。",
    },
]


def now() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


SENSITIVE_KEY_RE = re.compile(
    r"(?i)(token|authorization|cookie|password|secret|private.?key|body|payload|content)")
# Structural values are identifiers, not free text; they must stay readable so
# evidence can be checked without re-triggering the text redaction.
STRUCTURAL_KEYS = {"check", "id", "title", "automation", "status", "mode",
                   "name", "bundle", "tool", "tools"}


def sanitize(value: Any, key: str = "") -> Any:
    """Recursively redact values before they can enter reports."""
    if isinstance(value, dict):
        out: dict[str, Any] = {}
        for child_key, child in value.items():
            if SENSITIVE_KEY_RE.search(child_key):
                out[child_key] = "<redacted>"
            else:
                out[child_key] = sanitize(child, child_key)
        return out
    if isinstance(value, list):
        return [sanitize(item, key) for item in value]
    if isinstance(value, str):
        if key in STRUCTURAL_KEYS:
            return value[:500]
        text = SENSITIVE_RE.sub("<redacted>", value)
        if len(text) > 500:
            text = text[:500] + "<truncated>"
        return text
    return value


class Hdc:
    def __init__(self, executable: str, device: str | None):
        self.executable = executable
        self.device = device

    def run(self, *args: str, timeout: int = 20) -> subprocess.CompletedProcess[str]:
        command = [self.executable]
        if self.device:
            command += ["-t", self.device]
        command += list(args)
        return subprocess.run(command, capture_output=True, text=True, encoding="utf-8",
                              errors="replace", timeout=timeout, check=False)

    def targets(self) -> list[str]:
        result = self.run("list", "targets")
        if result.returncode != 0:
            return []
        return [line.strip() for line in result.stdout.splitlines()
                if line.strip() and line.strip() != "[Empty]"]


class McpError(RuntimeError):
    pass


class McpSession:
    """Minimal authenticated client; the token never enters a report/argv."""

    def __init__(self, port: int, token: str):
        self.port = port
        self.token = token
        self.next_id = 1

    def post(self, payload: dict[str, Any], authenticated: bool = True) -> tuple[int, dict[str, Any] | None]:
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=15)
        headers = {"Content-Type": "application/json"}
        if authenticated:
            headers["Authorization"] = "Bearer " + self.token
        try:
            connection.request("POST", "/mcp", body=json.dumps(payload), headers=headers)
            response = connection.getresponse()
            raw = response.read(2 * 1024 * 1024)
            return response.status, json.loads(raw) if raw else None
        finally:
            connection.close()

    def rpc(self, method: str, params: dict[str, Any] | None = None,
            authenticated: bool = True) -> tuple[int, dict[str, Any] | None]:
        request_id = self.next_id
        self.next_id += 1
        return self.post({"jsonrpc": "2.0", "id": request_id, "method": method,
                          "params": params or {}}, authenticated)

    def call(self, name: str, arguments: dict[str, Any] | None = None) -> dict[str, Any]:
        status, response = self.rpc("tools/call", {
            "name": name, "arguments": arguments or {}})
        if status != 200 or response is None or "error" in response:
            raise McpError(f"mcp_transport_or_rpc:{status}")
        result = response.get("result", {})
        if result.get("isError"):
            text = result.get("content", [{}])[0].get("text", "")
            # Only a bounded stable-looking code is retained by callers.
            raise McpError(str(text)[:160])
        text = result.get("content", [{}])[0].get("text", "{}")
        try:
            return json.loads(text)
        except json.JSONDecodeError:
            return {"text": text[:160]}


class Inconclusive(RuntimeError):
    """Raised when the device/app state prevents an honest pass/fail call."""


class Forward:
    def __init__(self, hdc: Hdc, local: int, device_port: int):
        self.hdc = hdc
        self.local = local
        self.device_port = device_port
        self.added = False
        self.cleanup_ok: bool | None = None

    def __enter__(self) -> "Forward":
        result = self.hdc.run("fport", f"tcp:{self.local}", f"tcp:{self.device_port}")
        if result.returncode != 0:
            raise McpError("fport_add_failed")
        self.added = True
        return self

    def __exit__(self, exc_type: Any, exc: Any, traceback: Any) -> None:
        if not self.added:
            return
        result = self.hdc.run("fport", "rm", f"tcp:{self.local}", f"tcp:{self.device_port}")
        self.added = False
        # Never raise from cleanup: a leaked forward is reported as evidence so
        # a pass cannot hide a device left in a mutated state.
        self.cleanup_ok = result.returncode == 0


def read_mcp_token(hdc: Hdc, bundle: str) -> str:
    # Never include preferences stdout in logs/evidence.
    result = hdc.run("shell", "-b", bundle, "cat",
                     "data/storage/el2/base/files/ui_config.json")
    if result.returncode != 0:
        raise McpError("preferences_read_failed")
    try:
        preferences = json.loads(result.stdout)
        token = preferences["nativeMcp"]["token"]
    except (json.JSONDecodeError, KeyError, TypeError):
        raise McpError("mcp_token_unavailable") from None
    if not isinstance(token, str) or len(token) < 16:
        raise McpError("mcp_token_unavailable")
    return token


def proxy_synthetic_response(port: int, url: str) -> tuple[int, bytes]:
    """Send an absolute-form GET through the device's forwarded proxy port."""
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=20)
    try:
        connection.request("GET", url, headers={"Connection": "close"})
        response = connection.getresponse()
        body = response.read(65536)
        return response.status, body
    finally:
        connection.close()


def case_by_id(case_id: str) -> dict[str, Any]:
    for case in CASES:
        if case["id"] == case_id:
            return case
    raise KeyError(case_id)


def planned_result(case: dict[str, Any], status: str, reason: str,
                   kind: str | None = None) -> dict[str, Any]:
    return {
        "id": case["id"], "title": case["title"],
        "automation": kind or case["kind"], "status": status, "reason": reason,
        "startedAt": now(), "finishedAt": now(), "observations": [],
        "cleanup": {"attempted": False, "ok": None},
        "evidenceSchema": 1,
    }


def load_manual(path: Path | None, selected: set[str]) -> dict[str, dict[str, Any]]:
    if path is None:
        return {}
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    rows = data.get("results", data if isinstance(data, list) else [])
    allowed = {"pass", "fail", "inconclusive", "blocked"}
    out: dict[str, dict[str, Any]] = {}
    for row in rows:
        case_id = str(row.get("id", ""))
        if case_id not in selected:
            continue
        status = row.get("status")
        if status not in allowed:
            raise ValueError(f"{case_id}: invalid manual status {status!r}")
        out[case_id] = {
            "status": status,
            "reason": str(row.get("reason", "manual record"))[:500],
            "observations": sanitize(row.get("observations", [])),
            "operator": "human",
        }
    return out


# Keep in sync with native-backend/src/mcp/surface.cpp (destructive flags) and
# contracts/mcp-surface.json. A drifting count fails the case instead of being
# silently accepted.
EXPECTED_MCP_TOOLS = 45
EXPECTED_CONFIRMATION_TOOLS = 12


def _expect(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def _mcp_failure_reason(error: McpError) -> str:
    return f"mcp unavailable: {str(error)[:240]}"


def run_mcp_boundary(hdc: Hdc, args: argparse.Namespace) -> dict[str, Any]:
    """Case 5.14: loopback auth, confirmation and default redaction checks."""
    case = case_by_id("5.14")
    result = planned_result(case, "blocked", "MCP boundary checks did not complete")
    observations: list[dict[str, Any]] = []
    forward: Forward | None = None
    try:
        forward = Forward(hdc, args.mcp_port, args.device_mcp_port)
        with forward:
            token = read_mcp_token(hdc, args.bundle)
            session = McpSession(args.mcp_port, token)
            anonymous, _ = session.rpc("tools/list", {}, authenticated=False)
            observations.append({"check": "anonymous_tools_list", "http": anonymous})
            _expect(anonymous == 401, "anonymous_mcp_request_accepted")
            wrong_status, _ = McpSession(args.mcp_port, "0" * 48).rpc("tools/list", {})
            observations.append({"check": "wrong_token", "http": wrong_status})
            _expect(wrong_status in (401, 429), "wrong_token_not_rejected")
            status, body = session.rpc("tools/list", {})
            tools = ((body or {}).get("result") or {}).get("tools") or []
            confirm_count = sum(1 for tool in tools if tool.get("confirmationRequired") is True)
            observations.append({"check": "tools_list", "http": status,
                                 "tools": len(tools),
                                 "confirmationRequired": confirm_count})
            _expect(status == 200, "tools_list_http_failed")
            _expect(len(tools) == EXPECTED_MCP_TOOLS, "tool_count_changed")
            _expect(all("confirmationRequired" in tool for tool in tools),
                    "confirmationRequired_missing")
            _expect(confirm_count == EXPECTED_CONFIRMATION_TOOLS,
                    "confirmation_tool_count_changed")
            for name in ("send_request", "clear_session"):
                try:
                    session.call(name, {})
                except McpError as error:
                    _expect("confirmation_required" in str(error),
                            f"{name}_returned_unexpected_error")
                else:
                    raise AssertionError(f"{name}_accepted_without_confirm")
            observations.append({"check": "confirmation_required",
                                 "tools": ["send_request", "clear_session"]})
            try:
                session.call("get_flow_body", {"recordId": 1})
            except McpError as error:
                _expect("raw_content_redacted" in str(error), "raw_body_not_denied")
            else:
                raise AssertionError("raw_body_allowed_by_default")
            observations.append({"check": "raw_body_default_denied", "ok": True})
            audit = hdc.run("shell", "-b", args.bundle, "cat",
                            "data/storage/el2/base/files/mcp-audit.jsonl")
            audit_text = audit.stdout if audit.returncode == 0 else ""
            observations.append({
                "check": "audit_contains_no_token",
                "readable": audit.returncode == 0,
                "bytes": len(audit_text.encode("utf-8", "replace")),
                "credentialLeaked": bool(token) and token in audit_text,
            })
            _expect(audit.returncode == 0, "audit_unreadable")
            _expect(token not in audit_text, "audit_contains_token")
        result["status"] = "pass"
        result["reason"] = "loopback auth, confirmation and redaction checks passed"
    except Inconclusive as error:
        result["status"] = "inconclusive"
        result["reason"] = str(error)[:300]
    except McpError as error:
        result["status"] = "inconclusive"
        result["reason"] = _mcp_failure_reason(error)
    except (AssertionError, OSError, subprocess.TimeoutExpired,
            http.client.HTTPException) as error:
        result["status"] = "fail"
        result["reason"] = (str(error) or type(error).__name__)[:300]
    finally:
        cleanup_ok = None if forward is None else forward.cleanup_ok
        result["observations"] = sanitize(observations)
        result["cleanup"] = {"attempted": forward is not None, "ok": cleanup_ok,
                             "plan": ["remove temporary fport"]}
        if cleanup_ok is False and result["status"] == "pass":
            result["status"] = "fail"
            result["reason"] = "fport_cleanup_failed"
    return result


def run_map_local_rule(hdc: Hdc, args: argparse.Namespace) -> dict[str, Any]:
    """Case 5.4: create, exercise and always remove one temporary map rule."""
    case = case_by_id("5.4")
    result = planned_result(case, "blocked", "map-local checks did not complete")
    observations: list[dict[str, Any]] = []
    nonce = hashlib.sha256(
        f"{time.time_ns()}:{os.getpid()}".encode("utf-8")).hexdigest()[:12]
    probe_url = f"http://p6-accept-{nonce}.invalid/probe"
    marker = f"p6-accept-body-{nonce}"
    mcp_forward: Forward | None = None
    proxy_forward: Forward | None = None
    session: McpSession | None = None
    created_index: int | None = None
    original_enabled: bool | None = None
    try:
        with ExitStack() as stack:
            mcp_forward = stack.enter_context(
                Forward(hdc, args.mcp_port, args.device_mcp_port))
            proxy_forward = stack.enter_context(
                Forward(hdc, args.proxy_port, args.device_proxy_port))
            try:
                session = McpSession(args.mcp_port, read_mcp_token(hdc, args.bundle))
                map_local = session.call("list_rules", {}).get("mapLocal", {})
                original_enabled = bool(map_local.get("enabled"))
                urls = [rule.get("url") for rule in map_local.get("rules", [])]
                observations.append({"check": "map_local_state",
                                     "enabled": original_enabled, "rules": len(urls),
                                     "uniqueUrlFree": probe_url not in urls})
                _expect(probe_url not in urls, "probe_url_already_exists")
                if not original_enabled:
                    raise Inconclusive("map-local rules are globally disabled")
                created = session.call("create_map_local", {
                    "url": probe_url, "name": f"p6-accept-{nonce}",
                    "status_code": 209, "body": marker})
                index = created.get("index")
                observations.append({"check": "create_rule",
                                     "created": created.get("created") is True,
                                     "index": index if isinstance(index, int) else None,
                                     "urlMatches": created.get("url") == probe_url})
                _expect(created.get("created") is True and isinstance(index, int),
                        "create_map_local_failed")
                created_index = index
                status, payload = proxy_synthetic_response(args.proxy_port, probe_url)
                observations.append({"check": "synthetic_response", "status": status,
                                     "length": len(payload),
                                     "sha256": hashlib.sha256(payload).hexdigest(),
                                     "bodyMatches": payload == marker.encode()})
                _expect(status == 209 and payload == marker.encode(),
                        "synthetic_response_mismatch")
                indexed = False
                for _ in range(20):
                    hits = session.call("search_flows",
                                        {"query": probe_url, "limit": 10}).get("hits", [])
                    indexed = any(hit.get("url") == probe_url and
                                  int(hit.get("status", 0)) == 209 for hit in hits)
                    if indexed:
                        break
                    time.sleep(0.25)
                observations.append({"check": "index_visible", "ok": indexed})
                _expect(indexed, "synthetic_flow_not_indexed")
                result["status"] = "pass"
                result["reason"] = "temporary map-local rule returned the fixed 209 response"
            finally:
                cleanup: dict[str, Any] = {"attempted": False, "ok": None}
                if session is not None and created_index is not None:
                    cleanup["attempted"] = True
                    try:
                        current = session.call("list_rules", {}).get("mapLocal", {})
                        rules = current.get("rules", [])
                        target = created_index
                        if not (0 <= target < len(rules) and
                                rules[target].get("url") == probe_url):
                            target = next((i for i, rule in enumerate(rules)
                                           if rule.get("url") == probe_url), -1)
                        if target < 0:
                            cleanup["ok"] = True
                            cleanup["note"] = "rule_already_absent"
                        else:
                            removed = session.call("remove_map_rule",
                                                   {"index": target, "confirm": True})
                            cleanup["ok"] = bool(removed.get("removed"))
                        after = session.call("list_rules", {}).get("mapLocal", {})
                        cleanup["rules"] = len(after.get("rules", []))
                        cleanup["enabledRestored"] = (
                            bool(after.get("enabled")) == bool(original_enabled))
                    except (McpError, OSError, http.client.HTTPException) as error:
                        cleanup["ok"] = False
                        cleanup["note"] = type(error).__name__
                observations.append({"check": "cleanup", **cleanup})
                result["cleanup"] = cleanup
                if cleanup["ok"] is False and result["status"] == "pass":
                    result["status"] = "fail"
                    result["reason"] = "map_rule_cleanup_failed"
    except Inconclusive as error:
        result["status"] = "inconclusive"
        result["reason"] = str(error)[:300]
    except McpError as error:
        result["status"] = "inconclusive"
        result["reason"] = _mcp_failure_reason(error)
    except (AssertionError, OSError, subprocess.TimeoutExpired,
            http.client.HTTPException) as error:
        result["status"] = "fail"
        result["reason"] = (str(error) or type(error).__name__)[:300]
    finally:
        forwards = [item for item in (mcp_forward, proxy_forward) if item is not None]
        forward_ok = None
        if forwards:
            forward_ok = all(item.cleanup_ok is True for item in forwards)
        result["observations"] = sanitize(observations)
        result.setdefault("cleanup", {"attempted": False, "ok": None})
        result["cleanup"]["forwards"] = {"attempted": bool(forwards), "ok": forward_ok}
        if forward_ok is False and result["status"] == "pass":
            result["status"] = "fail"
            result["reason"] = "fport_cleanup_failed"
    return result


def run() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hdc", default=os.environ.get("HDC", "hdc"))
    parser.add_argument("--device", help="hdc target id; required if multiple devices")
    parser.add_argument("--bundle", default=DEFAULT_BUNDLE)
    parser.add_argument("--only", action="append", help="case id; repeat or comma-separated")
    parser.add_argument("--list", action="store_true", dest="list_cases")
    parser.add_argument("--dry-run", action="store_true", help="never invoke hdc or mutate state")
    parser.add_argument("--manual", type=Path, help="JSON file with human pass/fail/inconclusive records")
    parser.add_argument("--mcp-port", type=int, default=19127,
                        help="local port for a temporary fport to device MCP 9127")
    parser.add_argument("--proxy-port", type=int, default=19099,
                        help="local port for a temporary fport to device proxy 9099")
    parser.add_argument("--device-mcp-port", type=int, default=9127)
    parser.add_argument("--device-proxy-port", type=int, default=9099)
    parser.add_argument("--automated", action="store_true",
                        help="allow supported MCP/map mutations on an authorized device")
    parser.add_argument("--out", type=Path, help="report path under build/device-test/")
    args = parser.parse_args()

    if args.list_cases:
        for case in CASES:
            print(f"{case['id']}\t{case['kind']}\t{case['title']}")
        return 0

    requested: list[str] = []
    for value in args.only or []:
        requested.extend(part.strip() for part in value.split(",") if part.strip())
    selected_ids = requested or [case["id"] for case in CASES]
    unknown = [case_id for case_id in selected_ids if case_id not in {c["id"] for c in CASES}]
    if unknown:
        parser.error("unknown case id(s): " + ", ".join(unknown))
    selected = set(selected_ids)
    manual = load_manual(args.manual, selected)

    report_dir = ROOT / "build/device-test" / dt.date.today().isoformat()
    report_dir.mkdir(parents=True, exist_ok=True)
    out_path = args.out or report_dir / f"acceptance-{time.strftime('%H%M%S')}.json"
    if not out_path.is_absolute():
        out_path = ROOT / out_path
    # Reports must stay in the ignored build tree unless an explicit absolute
    # path outside the repository is supplied by the operator.
    if ROOT in out_path.parents and "build" not in out_path.relative_to(ROOT).parts:
        parser.error("report must be under build/device-test or an explicit external path")

    results: list[dict[str, Any]] = []
    hdc_path = shutil.which(args.hdc) if not Path(args.hdc).is_absolute() else args.hdc
    targets: list[str] = []
    device_error = ""
    if args.dry_run:
        device_error = "dry-run: no device interaction attempted"
    elif not hdc_path or not Path(hdc_path).exists():
        device_error = "hdc not found; pass --hdc <SDK toolchains/hdc.exe>"
    else:
        hdc = Hdc(str(hdc_path), args.device)
        try:
            targets = hdc.targets()
            if not targets:
                device_error = "no authorized hdc target"
            elif args.device is None and len(targets) > 1:
                device_error = "multiple devices; pass --device"
        except (OSError, subprocess.TimeoutExpired) as error:
            device_error = f"hdc unavailable: {type(error).__name__}"

    for case_id in selected_ids:
        case = case_by_id(case_id)
        if case_id in manual:
            record = manual[case_id]
            result = planned_result(case, record["status"], record["reason"])
            result["observations"] = record["observations"]
            result["operator"] = "human"
        elif args.dry_run:
            result = planned_result(case, "blocked", device_error)
            result["cleanup"] = {"attempted": False, "ok": None,
                                 "plan": ["restore temporary rules/enabled state",
                                          "remove temporary fport/reverse forward",
                                          "stop only resources created by this run"]}
        elif device_error:
            result = planned_result(case, "blocked", device_error)
        elif case["kind"] == "manual":
            result = planned_result(case, "blocked",
                                    "device present; run the documented manual steps and supply --manual record")
        elif args.automated and case_id == "5.14":
            result = run_mcp_boundary(hdc, args)
        elif args.automated and case_id == "5.4":
            result = run_map_local_rule(hdc, args)
        else:
            # Semi-automated cases need the actual app/MCP/UI session and an
            # operator-supplied observation. Never infer success from a device
            # being connected or from a host-side test.
            result = planned_result(case, "blocked",
                                    "device present; execute documented steps and supply --manual evidence; "
                                    "5.4/5.14 also accept --automated")
        results.append(sanitize(result))

    summary: dict[str, int] = {}
    for result in results:
        summary[result["status"]] = summary.get(result["status"], 0) + 1
    report = {
        "schema": 1,
        "generatedAt": now(),
        "mode": "dry-run" if args.dry_run else "device-acceptance",
        "bundle": args.bundle,
        "device": {"targetCount": len(targets), "selected": args.device or None,
                   "available": bool(targets) and not device_error},
        "hostOnly": True,
        "deviceConclusion": "not_verified" if summary.get("pass", 0) == 0 else "see individual results",
        "auditUnverifiedPolicy": "unchanged; this tool never edits audit_coverage.py or P6 trace status",
        "summary": summary,
        "results": results,
        "sensitiveData": "reports contain status/reason/counts only after recursive key and pattern redaction",
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(sanitize(report), ensure_ascii=False, indent=2) + "\n",
                        encoding="utf-8")
    print(f"device acceptance report: {out_path}")
    print(json.dumps(summary, sort_keys=True))
    # blocked/inconclusive are not product failures, but neither is the run a
    # complete acceptance pass. Exit 2 means "evidence incomplete"; fail only
    # for an asserted product failure or invalid invocation.
    if summary.get("fail", 0):
        return 1
    if summary.get("pass", 0) != len(results):
        return 2
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(run())
    except (ValueError, KeyError, json.JSONDecodeError) as error:
        print(f"device_acceptance: {error}", file=sys.stderr)
        raise SystemExit(2)
