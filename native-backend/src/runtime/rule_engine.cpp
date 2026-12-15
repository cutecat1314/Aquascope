#include "rule_engine.h"

#include <openssl/evp.h>

#include <filesystem>

#include "../common/environment.h"
#include "../common/match.h"
#include "../interceptors/block.h"
#include "../interceptors/hosts.h"
#include "../interceptors/map.h"
#include "../interceptors/network_condition.h"
#include "../interceptors/rewrite.h"
#include "../interceptors/surge.h"
#include "../script/host.h"
#include "../storage/atomic_file.h"
#include "json_helpers.h"

namespace aquascope::runtime {
namespace {
using namespace interceptors;
class HookAdapter final : public Interceptor {
 public:
  using Handler = std::function<bool(Hook, Exchange*, std::string*)>;
  HookAdapter(std::string name, int priority, Handler run)
      : name_(std::move(name)), priority_(priority), run_(std::move(run)) {}
  std::string name() const override { return name_; }
  int priority() const override { return priority_; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override {
    return run_(hook, exchange, error);
  }

 private:
  std::string name_;
  int priority_;
  Handler run_;
};
json::Value Document(const json::Value& docs, const std::string& name) {
  const auto* doc = docs.Find(name);
  return doc ? *doc : json::Value::Object();
}
json::Value ExchangeJson(const Exchange& e) {
  auto out = json::Value::Object();
  out.Set("method", json::Value::String(e.method));
  out.Set("url", json::Value::String(e.url));
  auto headers = json::Value::Object();
  for (const auto& header : e.request_headers)
    headers.Set(header.name, json::Value::String(header.value));
  out.Set("headers", headers);
  auto response_headers = json::Value::Object();
  for (const auto& header : e.response_headers)
    response_headers.Set(header.name, json::Value::String(header.value));
  out.Set("responseHeaders", response_headers);
  out.Set("body", json::Value::String(e.request_body));
  out.Set("responseBody", json::Value::String(e.response_body));
  out.Set("statusCode", json::Value::Integer(e.status));
  return out;
}
bool Matches(const json::Value& rule, const std::string& url) {
  return Boolean(rule, "enabled", true) &&
         common::MatchUrl(Text(rule, "url", Text(rule, "urlPattern", "*")), url)
             .matched;
}
}  // namespace

RuleEngine::RuleEngine(std::string root, InterceptorChain* chain)
    : root_(std::move(root)), chain_(chain) {}
std::vector<std::string> RuleEngine::SurgeMitmHostnames() const {
  std::lock_guard<std::mutex> guard(mitm_mutex_);
  return surge_mitm_hostnames_;
}
bool RuleEngine::Apply(const json::Value& docs, uint64_t version,
                       std::string* error) {
  if (!docs.IsObject() || !chain_) {
    *error = "invalid_rule_snapshot";
    return false;
  }
  auto loader = [this](const std::string& relative, json::Value* out,
                       std::string* why) {
    std::filesystem::path path(relative);
    if (!path.is_absolute() || relative.rfind("/rewrite/", 0) == 0) {
      std::string clean = relative;
      while (!clean.empty() && (clean[0] == '/' || clean[0] == '\\'))
        clean.erase(0, 1);
      path = std::filesystem::path(root_) /
             (clean.rfind("rewrite/", 0) == 0 ? ".aquascope" : "") / clean;
    }
    const auto normalized = path.lexically_normal();
    const auto root = std::filesystem::path(root_).lexically_normal();
    const auto rel = normalized.lexically_relative(root);
    if (rel.empty() || *rel.begin() == "..") {
      *why = "rule_path_outside_support";
      return false;
    }
    std::string data;
    if (!storage::ReadFileBytes(normalized.string(), &data) ||
        !json::Parse(data, out).ok) {
      *why = "rule_item_read_failed";
      return false;
    }
    return true;
  };
  HostsTable hosts;
  MapTable map;
  RewriteTable rewrite;
  BlockTable block;
  SurgeTable surge;
  if (!HostsTable::Load(Document(docs, "hosts"), &hosts, error) ||
      !map.Load(Document(docs, "map"), loader, error) ||
      !rewrite.Load(Document(docs, "rewrite"), loader, error) ||
      !BlockTable::Load(Document(docs, "block"), &block, error) ||
      !SurgeTable::Load(Document(docs, "surge"), Document(docs, "plugin"),
                        root_, &surge, error))
    return false;
  {
    // The table is about to be moved into the interceptor; keep the derived
    // MITM host list so the TLS layer can honour module `[MITM]` sections.
    std::lock_guard<std::mutex> guard(mitm_mutex_);
    surge_mitm_hostnames_ = surge.MitmHostnames();
  }
  auto env = environment::ParseConfig(Document(docs, "environment"));
  auto map_script = [root = root_, fetch = fetch_](
                        const std::string& source, const std::string& request,
                        const std::function<bool()>& cancelled,
                        std::string* response, std::string* why) {
    script::ScriptHost host(root, {}, fetch);
    auto result = host.Run(source, request, cancelled);
    *response = result.output;
    *why = result.error;
    return result.ok;
  };
  std::vector<std::shared_ptr<Interceptor>> hooks;
  hooks.push_back(std::make_shared<SurgeInterceptor>(
      std::move(surge), fetch_, request_fetch_));
  hooks.push_back(std::make_shared<HostsInterceptor>(std::move(hosts)));
  hooks.push_back(
      std::make_shared<MapInterceptor>(std::move(map), map_script, env));
  hooks.push_back(
      std::make_shared<RewriteInterceptor>(std::move(rewrite), env));
  auto breakpoint = Document(docs, "breakpoint");
  hooks.push_back(std::make_shared<HookAdapter>(
      "breakpoint", 0,
      [this, breakpoint](Hook hook, Exchange* e, std::string* why) {
        if (!Boolean(breakpoint, "enabled", true) ||
            (hook != Hook::kOnRequest && hook != Hook::kOnResponse))
          return false;
        const bool response = hook == Hook::kOnResponse;
        for (const auto& rule : Items(breakpoint)) {
          if (!Matches(rule, e->url) ||
              !Boolean(rule,
                       response ? "interceptResponse" : "interceptRequest",
                       true))
            continue;
          if (!Text(rule, "method").empty() &&
              Text(rule, "method") != e->method)
            continue;
          PauseEntry entry;
          entry.key = {e->request_id,
                       response ? PausePhase::kResponse : PausePhase::kRequest,
                       static_cast<uint32_t>(e->epoch), response ? 2u : 1u};
          entry.request_head = http1::SerializeRequestHead(
              {e->method, e->url, "HTTP/1.1", e->request_headers});
          if (response)
            entry.response_head = http1::SerializeResponseHead(
                {"HTTP/1.1", e->status, e->response_reason,
                 e->response_headers});
          entry.original_body = response ? e->response_body : e->request_body;
          if (pauses_.Pause(entry) != PauseStatus::kOk) {
            *why = "breakpoint_queue_full";
            return false;
          }
          Decision d;
          auto status = pauses_.Wait(entry.key, 60000, &d);
          pauses_.Release(entry.key);
          if (status != PauseStatus::kOk || d.kind == DecisionKind::kTimeout)
            return false;
          if (d.kind == DecisionKind::kDrop ||
              d.kind == DecisionKind::kClosed) {
            if (response)
              e->blocked_response = true;
            else
              e->blocked_request = true;
            return true;
          }
          if (!d.method.empty()) e->method = d.method;
          if (!d.uri.empty()) e->url = d.uri;
          if (response && d.status) e->status = d.status;
          if (response && !d.reason.empty()) e->response_reason = d.reason;
          if (!d.headers.empty()) {
            if (response)
              e->response_headers = d.headers;
            else
              e->request_headers = d.headers;
          }
          if (d.body.kind != BodyEditKind::kOriginal) {
            std::string bytes = d.body.value;
            if (d.body.kind == BodyEditKind::kFileRef &&
                !storage::ReadFileBytes(d.body.value, &bytes)) {
              *why = "body_file_read_failed";
              return false;
            }
            if (d.body.kind == BodyEditKind::kBase64) {
              std::string decoded((bytes.size() / 4 + 1) * 3, '\0');
              int size = EVP_DecodeBlock(
                  reinterpret_cast<unsigned char*>(&decoded[0]),
                  reinterpret_cast<const unsigned char*>(bytes.data()),
                  static_cast<int>(bytes.size()));
              if (size < 0) {
                *why = "invalid_base64";
                return false;
              }
              while (!bytes.empty() && bytes.back() == '=') {
                --size;
                bytes.pop_back();
              }
              decoded.resize(size);
              bytes = std::move(decoded);
            }
            if (response)
              e->response_body = std::move(bytes);
            else
              e->request_body = std::move(bytes);
          }
          break;
        }
        return false;
      }));
  auto scripts = Document(docs, "script");
  hooks.push_back(std::make_shared<HookAdapter>(
      "script", 0,
      [scripts, root = root_, fetch = fetch_](Hook hook, Exchange* e,
                                              std::string* why) {
        if (!Boolean(scripts, "enabled", true) ||
            (hook != Hook::kOnRequest && hook != Hook::kOnResponse))
          return false;
        for (const auto& rule : Items(scripts)) {
          if (!Boolean(rule, "enabled", true)) continue;
          bool match = false;
          const auto* urls = rule.Find("urls");
          if (urls && urls->IsArray())
            for (const auto& url : urls->array)
              match =
                  match || common::MatchUrl(url.AsString(""), e->url).matched;
          if (!match) continue;
          std::string source = Text(rule, "script");
          if (source.empty() && !Text(rule, "scriptPath").empty())
            storage::ReadFileBytes(root + "/" + Text(rule, "scriptPath"),
                                   &source);
          if (source.empty()) {
            *why = "script_source_missing";
            continue;
          }
          // Reuse ScriptHost's __request binding; consume the hook exactly
          // once.
          source += "\nvar __ppHook=globalThis." +
                    std::string(hook == Hook::kOnRequest ? "onRequest"
                                                         : "onResponse") +
                    "; globalThis.onRequest=undefined; (function(){return "
                    "JSON.stringify(typeof "
                    "__ppHook==='function'?__ppHook({},__request" +
                    std::string(hook == Hook::kOnResponse
                                    ? ",Object.assign({},__request,{body:__"
                                      "request.responseBody,headers:__request."
                                      "responseHeaders})"
                                    : "") +
                    "):__request);})()";
          script::ScriptHost host(root, {}, fetch);
          auto result = host.Run(source, json::Serialize(ExchangeJson(*e)),
                                  e->cancelled);
          if (!result.ok) {
            *why = result.error;
            continue;
          }
          json::Value changed;
          if (json::Parse(result.output, &changed).ok && changed.IsObject()) {
            const auto* headers = changed.Find("headers");
            if (headers && headers->IsObject()) {
              auto& target = hook == Hook::kOnRequest ? e->request_headers
                                                      : e->response_headers;
              target.clear();
              for (const auto& pair : headers->object)
                target.push_back({pair.first, pair.second.AsString("")});
            }
            if (hook == Hook::kOnRequest) {
              e->method = Text(changed, "method", e->method);
              e->url = Text(changed, "url", e->url);
              e->request_body = Text(changed, "body", e->request_body);
            } else {
              e->status =
                  static_cast<int>(Number(changed, "statusCode", e->status));
              e->response_body = Text(changed, "body", e->response_body);
            }
          }
        }
        return false;
      }));
  hooks.push_back(std::make_shared<BlockInterceptor>(std::move(block)));
  auto report = report_;
  hooks.push_back(std::make_shared<HookAdapter>(
      "report", 1000, [report](Hook hook, Exchange* e, std::string*) {
        if (report && hook == Hook::kOnResponse)
          report(json::Serialize(ExchangeJson(*e)));
        return false;
      }));
  auto weak = Document(docs, "network_condition");
  auto network = std::make_shared<NetworkCondition>();
  NetworkConditionConfig config;
  config.enabled = Boolean(weak, "enabled");
  if (auto* rate = weak.Find("failureRate"))
    config.failure_rate = rate->AsDouble(0.0);
  config.latency_ms = static_cast<int>(Number(weak, "latencyMs"));
  config.bandwidth_kbps = static_cast<int>(Number(weak, "bandwidthKbps"));
  for (const auto& rule : Items(weak)) {
    NetworkConditionRule r;
    r.url_pattern = Text(rule, "url");
    if (auto* rate = rule.Find("failureRate"))
      r.failure_rate = rate->AsDouble(0.0);
    r.latency_ms = static_cast<int>(Number(rule, "latencyMs"));
    r.bandwidth_kbps = static_cast<int>(Number(rule, "bandwidthKbps"));
    config.rules.push_back(r);
  }
  network->Configure(config);
  hooks.push_back(std::make_shared<HookAdapter>(
      "networkCondition", 1000,
      [network](Hook hook, Exchange* e, std::string* why) {
        if (hook != Hook::kOnRequest) return false;
        auto status =
            network->Apply(e->url, e->request_body.size(), nullptr, why);
        if (status != WeakStatus::kOk) {
          e->blocked_request = true;
          return true;
        }
        return false;
      }));
  chain_->Apply(std::move(hooks), version);
  return true;
}
}  // namespace aquascope::runtime
