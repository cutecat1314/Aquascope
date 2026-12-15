#include <algorithm>
#include <cctype>
#include <filesystem>
#include <map>
#include <sstream>

#include "../interceptors/rule_crud.h"
#include "../storage/atomic_file.h"
#include "../storage/config_store.h"
#include "../storage/rule_store.h"
#include "../tools/advanced.h"
#include "../tools/features.h"
#include "../tools/qr.h"
#include "../tools/script_console.h"
#include "../tools/tools.h"
#include "json_helpers.h"
#include "native_backend.h"

namespace aquascope::runtime {
namespace {
using json::Value;
Value EditorState(const std::string& feature) {
  auto value = Value::Object();
  value.Set("version", Value::Integer(1));
  value.Set("feature", Value::String(feature));
  for (auto key : {"fields", "actions", "items"})
    value.Set(key, Value::Array());
  for (auto key : {"output", "token", "target", "route", "routeTarget"})
    value.Set(key, Value::String(""));
  value.Set("selected", Value::Integer(-1));
  value.Set("offset", Value::Integer(0));
  value.Set("total", Value::Integer(0));
  value.Set("connected", Value::Bool(false));
  return value;
}
void Field(Value* state, const std::string& id, const std::string& value,
           const std::string& kind = "text") {
  if (value.size() > 512u * 1024u)
    throw std::runtime_error("editor_field_limit_use_file_reference");
  auto field = Value::Object();
  field.Set("id", Value::String(id));
  field.Set("label", Value::String(id));
  field.Set("value", Value::String(value));
  field.Set("kind", Value::String(kind));
  field.Set("choices", Value::Array());
  field.Set("choiceLabels", Value::Array());
  state->Find("fields")->Push(field);
}
void Actions(Value* state, std::initializer_list<const char*> actions) {
  for (auto action : actions)
    state->Find("actions")->Push(Value::String(action));
}
void Item(Value* state, const std::string& id, const std::string& title,
          const std::string& detail = "", bool enabled = true) {
  auto item = Value::Object();
  item.Set("id", Value::String(id));
  item.Set("title", Value::String(title.substr(0, 8192)));
  item.Set("detail", Value::String(detail.substr(0, 8192)));
  item.Set("enabled", Value::Bool(enabled));
  state->Find("items")->Push(item);
}
int64_t Selection(const Value& query) {
  auto selected = Number(query, "selected", -1);
  auto item = Text(query, "item");
  if (!item.empty()) {
    try {
      std::size_t used;
      auto index = std::stoll(item, &used);
      if (used == item.size()) selected = index;
    } catch (...) {
    }
  }
  return selected;
}
std::vector<http1::Header> Headers(const std::string& text) {
  std::vector<http1::Header> out;
  if (text.empty()) return out;
  auto doc = Parse(text);
  if (doc.IsObject()) {
    for (const auto& pair : doc.object) {
      if (pair.second.IsArray())
        for (const auto& value : pair.second.array)
          out.push_back({pair.first, value.AsString("")});
      else
        out.push_back({pair.first, pair.second.AsString("")});
    }
  } else if (doc.IsArray())
    for (const auto& value : doc.array)
      out.push_back({Text(value, "name"), Text(value, "value")});
  else
    throw std::runtime_error("invalid_headers");
  return out;
}
Value HeaderJson(const std::vector<http1::Header>& headers) {
  auto out = Value::Array();
  for (const auto& header : headers) {
    auto item = Value::Object();
    item.Set("name", Value::String(header.name));
    item.Set("value", Value::String(header.value));
    out.Push(item);
  }
  return out;
}
std::string Pretty(const Value& value) {
  auto result = tools::RunTool("json.format", json::Serialize(value));
  return result.ok ? result.output : json::Serialize(value);
}
// Media preview only accepts the types the ArkUI Image/Video components render.
std::string MediaMime(const std::string& extension) {
  static const std::map<std::string, std::string> kTypes = {
      {".png", "image/png"},       {".jpg", "image/jpeg"},
      {".jpeg", "image/jpeg"},     {".gif", "image/gif"},
      {".webp", "image/webp"},     {".bmp", "image/bmp"},
      {".heic", "image/heic"},     {".mp4", "video/mp4"},
      {".m4v", "video/mp4"},       {".webm", "video/webm"},
      {".mov", "video/quicktime"}, {".mkv", "video/x-matroska"}};
  const auto found = kTypes.find(extension);
  return found == kTypes.end() ? std::string() : found->second;
}
constexpr std::size_t kMediaMaxBytes = 64u * 1024u * 1024u;
// Rule identity only exists for the five MCP rule documents; the other editor
// forms keep their own stable keys (host pattern, environment id).
bool HasRuleIdentity(const std::string& kind) {
  return kind == "block" || kind == "breakpoint" || kind == "map" ||
         kind == "rewrite" || kind == "script" || kind == "surge" ||
         kind == "plugin";
}
// The editor is a rule writer too: a save keeps the id the editor opened, and
// create/import mint a fresh one when the value is missing or duplicated.
std::string RuleIdFor(const std::string& kind, const std::string& current,
                      const std::vector<std::string>& taken) {
  if (storage::IsRuleId(kind, current) &&
      std::find(taken.begin(), taken.end(), current) == taken.end())
    return current;
  return storage::NewRuleId(kind);
}
}  // namespace

std::string NativeBackend::Editor(const std::string& payload) {
  if (payload.size() > 4u * 1024u * 1024u)
    throw std::runtime_error("editor_input_limit");
  auto query = Parse(payload);
  auto feature = Text(query, "feature"), action = Text(query, "action", "get");
  if (feature == "certificates") return CertificateEditor(query);
  if (feature == "history" && action.rfind("history_", 0) == 0) return HistoryEditor(query);
  if (!tools::FindFeature(feature)) throw std::runtime_error("unknown_feature");
  auto fields = Fields(query);
  auto state = EditorState(feature);
  std::string output;
  auto text = [&](const std::string& key, const std::string& fallback = "") {
    return Text(fields, key, fallback);
  };
  bool get = action == "get" || action == "poll" || action == "refresh" ||
             action == "logs_refresh";
  if (feature == "paused") {
    auto pending = engine_.pauses().Pending();
    std::string token = Text(query, "token", Text(query, "item"));
    if (action == "edit") token = Text(query, "item", token);
    interceptors::PauseEntry entry;
    bool found = false;
    for (const auto& value : pending)
      if (value.key.Serialize() == token) {
        entry = value;
        found = true;
      }
    if (!found && !pending.empty()) {
      entry = pending.front();
      token = entry.key.Serialize();
      found = true;
    }
    if (action == "resume" || action == "drop" || action == "cancel") {
      if (!found || token != Text(query, "token", token))
        throw std::runtime_error("pause_expired");
      interceptors::Decision decision;
      decision.kind = action == "resume" ? interceptors::DecisionKind::kResume
                                         : interceptors::DecisionKind::kDrop;
      decision.method = text("method");
      decision.uri = text("url");
      decision.reason = text("reason");
      if (!text("status").empty()) {
        try {
          decision.status = std::stoi(text("status"));
        } catch (...) {
          throw std::runtime_error("invalid_edit:status");
        }
      }
      if (!text("headers").empty()) decision.headers = Headers(text("headers"));
      auto body_kind = text("bodyKind", "original");
      decision.body.kind =
          body_kind == "text"     ? interceptors::BodyEditKind::kText
          : body_kind == "base64" ? interceptors::BodyEditKind::kBase64
          : body_kind == "file"   ? interceptors::BodyEditKind::kFileRef
                                  : interceptors::BodyEditKind::kOriginal;
      decision.body.value = text("body");
      std::string error;
      if (engine_.pauses().Decide(entry.key, std::move(decision), &error) !=
          interceptors::PauseStatus::kOk)
        throw std::runtime_error(error.empty() ? "pause_expired" : error);
      pending = engine_.pauses().Pending();
      found = false;
    } else if (!get && action != "edit")
      throw std::runtime_error("unknown_pause_action");
    for (const auto& value : pending)
      Item(&state, value.key.Serialize(),
           value.request_head.substr(0, value.request_head.find("\r\n")),
           value.key.phase == interceptors::PausePhase::kResponse ? "response"
                                                                  : "request");
    state.Set("total", Value::Integer(pending.size()));
    state.Set("token", Value::String(found ? token : ""));
    if (found) {
      http1::RequestHead request;
      http1::ResponseHead response;
      std::size_t used;
      std::string error;
      http1::ParseRequestHead(entry.request_head, &used, &request, &error);
      http1::ParseResponseHead(entry.response_head, &used, &response, &error);
      Field(&state, "method", request.method);
      Field(&state, "url", request.target);
      Field(&state, "status",
            response.status ? std::to_string(response.status) : "");
      Field(&state, "reason", response.reason);
      Field(&state, "headers",
            Pretty(HeaderJson(entry.key.phase ==
                                      interceptors::PausePhase::kResponse
                                  ? response.headers
                                  : request.headers)),
            "json");
      Field(&state, "bodyKind", "original");
      Field(
          &state, "body",
          entry.original_body.size() <= 512u * 1024u ? entry.original_body : "",
          "code");
      Actions(&state, {"get", "resume", "drop"});
    } else
      Actions(&state, {"get"});
  } else if (tools::IsRuleFeature(feature) || feature == "weakNetwork") {
    std::lock_guard<std::recursive_mutex> lock(control_);
    auto kind = feature == "scripts"       ? "script"
                : feature == "weakNetwork" ? "network_condition"
                                           : feature;
    auto* source = documents_.Find(kind);
    if (!source) throw std::runtime_error("unknown_rule_kind");
    auto doc = *source;
    if (!doc.Find("list")) {
      auto list = Value::Array();
      for (const auto& item : Items(doc)) list.Push(item);
      doc.Set("list", list);
    }
    auto selected = Selection(query);
    auto list = Items(doc);
    // The ArkTS rule page passes an item id opaquely; resolve it back to the
    // position this editor rendered so identity, not a stale offset, selects
    // the rule.
    const std::string item_key = Text(query, "item");
    if (!item_key.empty() &&
        item_key.find_first_not_of("0123456789") != std::string::npos) {
      selected = -1;
      for (std::size_t offset = 0; offset < list.size(); ++offset)
        if (Text(list[offset], "id") == item_key) {
          selected = static_cast<int64_t>(offset);
          break;
        }
      if (selected < 0) throw std::runtime_error("rule_not_found");
    }
    if (action == "new") selected = -1;
    if (!get && action != "edit" && action != "new" && action != "export") {
      // The rule editor is a writer too: refuse a save whose view predates a
      // commit from MCP or another editor action. The revision field round
      // trips through the normal field transport, so stale UIs cannot
      // overwrite a rule they never read.
      const std::string requested = text("revision");
      if (!requested.empty()) {
        int64_t requested_revision = -1;
        try {
          std::size_t used = 0;
          requested_revision = std::stoll(requested, &used);
          if (used != requested.size()) requested_revision = -1;
        } catch (...) {
          requested_revision = -1;
        }
        if (requested_revision < 0 ||
            static_cast<uint64_t>(requested_revision) != version_.load())
          throw std::runtime_error("rules_changed");
      }
      std::vector<std::string> required =
          kind == "hosts"         ? std::vector<std::string>{"host"}
          : kind == "environment" ? std::vector<std::string>{"id", "name"}
          : kind == "crypto" ? std::vector<std::string>{"name", "urlPattern"}
          : kind == "script" ? std::vector<std::string>{}
          : kind == "surge"
              ? std::vector<std::string>{"type", "value", "policy"}
          : kind == "plugin" ? std::vector<std::string>{"name", "module"}
                             : std::vector<std::string>{"url"};
      interceptors::RuleCrud crud(doc, "list", required,
                                  [&](const Value& changed) {
                                    auto candidate = documents_;
                                    candidate.Set(kind, changed);
                                    std::string error;
                                    if (!CommitDocuments(candidate, &error))
                                      throw std::runtime_error(error);
                                    return true;
                                  });
      interceptors::CrudResult result;
      if (action == "save") {
        auto value = Parse(text("rule"));
        if (kind == "script" && value.IsObject()) {
          // The UI editor pulls remote_url through the same public-only,
          // https-only, capped transport as the MCP tools. A failed pull is
          // recorded on the rule as remoteError and never blocks the save.
          script::RemoteSyncRequest request;
          request.url = Text(value, "remoteUrl", Text(value, "remote_url"));
          request.refresh = Boolean(value, "refresh", false);
          std::string previous_script;
          std::string previous_url;
          int64_t previous_fetched_at = 0;
          if (selected >= 0 && selected < static_cast<int64_t>(list.size())) {
            const Value& previous = list[static_cast<std::size_t>(selected)];
            previous_url = Text(previous, "remoteUrl");
            previous_fetched_at = Number(previous, "remoteFetchedAt", 0);
            previous_script = Text(previous, "script");
          }
          const std::string authored = Text(value, "script");
          request.has_authored_script =
              !authored.empty() && authored != previous_script;
          request.previous_url = previous_url;
          request.previous_fetched_at_ms = previous_fetched_at;
          const script::RemoteSyncResult synced = script::SyncRemoteScript(
              request,
              [this](const std::string& url) {
                return FetchRemoteScript(url);
              },
              NowMs());
          if (synced.fetched) {
            value.Set("script", Value::String(synced.content));
            value.Set("remoteFetchedAt", Value::Integer(synced.fetched_at_ms));
            value.Set("remoteSha256", Value::String(synced.sha256));
            value.Set("remoteBytes",
                      Value::Integer(static_cast<int64_t>(synced.bytes)));
            script::EraseKey(&value, "remoteError");
          } else if (!synced.error.empty()) {
            value.Set("remoteError", Value::String(synced.error));
          }
        }
        if (HasRuleIdentity(kind)) {
          const bool updating =
              selected >= 0 && selected < static_cast<int64_t>(list.size());
          std::vector<std::string> taken;
          for (std::size_t offset = 0; offset < list.size(); ++offset)
            if (!updating || static_cast<int64_t>(offset) != selected)
              taken.push_back(Text(list[offset], "id"));
          const std::string opened =
              updating ? Text(list[static_cast<std::size_t>(selected)], "id")
                       : std::string();
          value.Set("id", Value::String(RuleIdFor(kind, opened, taken)));
        }
        result = selected < 0
                     ? crud.Create(value)
                     : crud.Update(static_cast<std::size_t>(selected), value);
      } else if (action == "delete")
        result = crud.Delete(static_cast<std::size_t>(selected));
      else if (action == "up" && selected > 0) {
        result = crud.Move(selected, selected - 1);
        --selected;
      } else if (action == "down" && selected >= 0) {
        result = crud.Move(selected, selected + 1);
        ++selected;
      } else if (action == "import") {
        auto imported = Parse(text("rule"));
        if (HasRuleIdentity(kind)) {
          json::Value* rows =
              imported.IsArray() ? &imported : imported.Find("list");
          if (rows != nullptr && rows->IsArray()) {
            std::vector<std::string> taken;
            for (const auto& existing : list)
              taken.push_back(Text(existing, "id"));
            for (auto& row : rows->array) {
              if (!row.IsObject()) continue;
              const std::string id = RuleIdFor(kind, Text(row, "id"), taken);
              row.Set("id", Value::String(id));
              taken.push_back(id);
            }
          }
        }
        result = crud.Import(imported);
      } else if (action == "save_global") {
        auto candidate = documents_;
        candidate.Find(kind)->Set("enabled",
                                  Value::Bool(text("enabled") == "true"));
        std::string error;
        if (!CommitDocuments(candidate, &error))
          throw std::runtime_error(error);
        result.ok = true;
      } else
        throw std::runtime_error("unknown_rule_action");
      if (!result.ok) throw std::runtime_error(result.error);
      doc = *documents_.Find(kind);
      list = Items(doc);
    }
    if (action == "export") output = json::Serialize(doc);
    auto offset =
        static_cast<std::size_t>(std::max<int64_t>(0, Number(query, "offset")));
    if (offset > list.size()) offset = list.size();
    for (auto i = offset; i < std::min(offset + 100, list.size()); ++i) {
      // Only the identity-aware kinds switch their item id; the other forms
      // keep the positional key the UI already uses.
      const std::string stable = HasRuleIdentity(kind) ? Text(list[i], "id")
                                                       : std::string();
      std::string title = Text(list[i], "name");
      if (title.empty()) title = Text(list[i], "url");
      if (title.empty()) title = Text(list[i], "host");
      if (title.empty() && kind == "surge") {
        title = Text(list[i], "type") + "," + Text(list[i], "value");
      }
      if (title.empty() && kind == "plugin") title = Text(list[i], "id");
      if (title.empty()) title = std::to_string(i);
      Item(&state, stable.empty() ? std::to_string(i) : stable, title,
           Text(list[i], "type"), Boolean(list[i], "enabled", true));
    }
    state.Set("offset", Value::Integer(offset));
    state.Set("total", Value::Integer(list.size()));
    if (selected >= static_cast<int64_t>(list.size())) selected = -1;
    state.Set("selected", Value::Integer(selected));
    Value edited = selected >= 0 ? list[selected] : Value::Object();
    if (selected < 0) {
      edited.Set("enabled", Value::Bool(true));
      if (kind == "hosts") {
        edited.Set("host", Value::String(""));
        edited.Set("toAddress", Value::String("127.0.0.1"));
      } else if (kind == "environment") {
        edited.Set("id",
                   Value::String("environment-" + std::to_string(NowMs())));
        edited.Set("name", Value::String("Environment"));
        edited.Set("variables", Value::Array());
      } else if (kind == "script") {
        edited.Set("urls", Value::Array());
        edited.Set("script", Value::String(mcp_rules_.ScriptTemplate()));
      } else if (kind == "surge") {
        edited.Set("name", Value::String(""));
        edited.Set("type", Value::String("DOMAIN-SUFFIX"));
        edited.Set("value", Value::String(""));
        edited.Set("policy", Value::String("DIRECT"));
      } else if (kind == "plugin") {
        edited.Set("name", Value::String(""));
        edited.Set("description", Value::String(""));
        edited.Set("module", Value::String(""));
        edited.Set("files", Value::Object());
      } else {
        edited.Set("url", Value::String("*"));
        if (kind == "block") edited.Set("type", Value::String("blockRequest"));
        if (kind == "breakpoint") {
          edited.Set("interceptRequest", Value::Bool(true));
          edited.Set("interceptResponse", Value::Bool(true));
        }
      }
    }
    // Resolve the existing immutable sidecar for editing instead of exposing an
    // obsolete index only.
    auto ref = Text(edited, kind == "map"       ? "itemPath"
                            : kind == "rewrite" ? "rewritePath"
                                                : "scriptPath");
    if (!ref.empty()) {
      std::string bytes;
      auto path =
          kind == "rewrite" ? root_ + "/.aquascope/" + ref : root_ + "/" + ref;
      if (storage::ReadFileBytes(path, &bytes)) {
        if (kind == "script")
          edited.Set("script", Value::String(bytes));
        else
          edited.Set(kind == "map" ? "item" : "items", Parse(bytes));
      }
    }
    Field(&state, "enabled", Boolean(doc, "enabled") ? "true" : "false",
          "bool");
    Field(&state, "revision", std::to_string(version_.load()));
    Field(&state, "rule", Pretty(edited), "json");
    Actions(&state, {"get", "new", "save", "delete", "up", "down", "import",
                     "export", "save_global"});
  } else if (feature == "http") {
    std::string method = text("method", "GET"), url = text("url"),
                headers = text("headers", "[]"), body = text("body");
    auto id = Number(query, "requestId");
    if (!id) {
      try {
        id = std::stoll(Text(query, "requestId", "0"));
      } catch (...) {
      }
    }
    query::RecordSummary record;
    if (id && index_.Find(id, &record) == query::QueryStatus::kOk && get &&
        url.empty()) {
      method = record.method;
      url = record.url;
      headers = Pretty(HeaderJson(record.request_headers));
      bodies_.Read(record.request_body_id, 0,
                   static_cast<std::size_t>(record.request_bytes), &body);
    }
    if (action == "run" || action == "send") {
      tools::HttpSpec request;
      request.ca_directory = ca_directory_;
      request.ca_pem = upstream_ca_pem_;
      // The user typed this target, so local-network destinations stay usable.
      request.scope = tools::OutboundScope::kLocalNetwork;
      request.method = method;
      request.url = url;
      request.headers = Headers(headers);
      request.body = body;
      auto result = tools::ExecuteHttp(request);
      if (!result.ok) throw std::runtime_error(result.error);
      auto response = Value::Object();
      response.Set("status", Value::Integer(result.status));
      response.Set("reason", Value::String(result.reason));
      response.Set("headers", HeaderJson(result.headers));
      response.Set("body", Value::String(result.body));
      output = Pretty(response);
    } else if (action == "export") {
      tools::CurlRequest request;
      request.method = method;
      request.url = url;
      request.body = body;
      for (const auto& h : Headers(headers))
        request.headers.emplace_back(h.name, h.value);
      output = tools::CurlExport(request);
    } else if (action == "import") {
      tools::CurlRequest request;
      std::string error;
      if (!tools::CurlParse(text("curl"), &request, &error))
        throw std::runtime_error(error);
      method = request.method;
      url = request.url;
      body = request.body;
      std::vector<http1::Header> rows;
      for (const auto& h : request.headers) rows.push_back({h.first, h.second});
      headers = Pretty(HeaderJson(rows));
    } else if (!get)
      throw std::runtime_error("unknown_http_action");
    Field(&state, "method", method);
    Field(&state, "url", url);
    Field(&state, "headers", headers, "json");
    Field(&state, "body", body, "code");
    Field(&state, "curl", text("curl"), "code");
    Actions(&state, {"get", "run", "import", "export"});
  } else if (feature == "replay") {
    std::unique_lock<std::recursive_mutex> lock(control_);
    auto entries = replay_.List();
    auto before = entries;
    auto position = Number(query, "selected", -1);
    uint64_t id = 0;
    if (position >= 0 && static_cast<std::size_t>(position) < entries.size())
      id = entries[position].id;
    if (!Text(query, "item").empty())
      id = static_cast<uint64_t>(Selection(query));
    if (action == "new") id = 0;
    if (action == "save") {
      tools::HttpSpec request;
      request.ca_directory = ca_directory_;
      request.ca_pem = upstream_ca_pem_;
      request.scope = tools::OutboundScope::kLocalNetwork;
      request.method = text("method", "GET");
      request.url = text("url");
      request.body = text("body");
      request.headers = Headers(text("headers", "[]"));
      if (request.url.empty()) throw std::runtime_error("url_required");
      if (id) {
        if (!replay_.Update(id, text("name", request.url), request))
          throw std::runtime_error("replay_not_found");
      } else
        id = replay_.Add(text("name", request.url), request);
    } else if (action == "run") {
      tools::ReplayEntry entry;
      if (!replay_.Find(id, &entry))
        throw std::runtime_error("replay_not_found");
      // The persisted entry does not carry a scope, and replaying a capture of
      // a LAN host is a normal user action, so widen it here.
      entry.spec.scope = tools::OutboundScope::kLocalNetwork;
      lock.unlock();
      auto result = tools::ExecuteHttp(entry.spec);
      lock.lock();
      if (!result.ok) throw std::runtime_error(result.error);
      output = std::to_string(result.status) + "\n" + result.body;
    } else if (action == "delete") {
      if (!replay_.Remove(id)) throw std::runtime_error("replay_not_found");
      id = 0;
    } else if (!get && action != "edit" && action != "new")
      throw std::runtime_error("unknown_replay_action");
    entries = replay_.List();
    if (action == "save" || action == "delete") {
      auto saved = Value::Array();
      for (const auto& entry : entries) {
        auto row = Value::Object();
        row.Set("id", Value::Integer(entry.id));
        row.Set("name", Value::String(entry.name));
        row.Set("url", Value::String(entry.spec.url));
        row.Set("method", Value::String(entry.spec.method));
        row.Set("body", Value::String(entry.spec.body));
        row.Set("headers", HeaderJson(entry.spec.headers));
        saved.Push(row);
      }
      auto old = preferences_;
      preferences_.Set("nativeReplay", saved);
      try {
        SavePreferences();
      } catch (...) {
        preferences_ = old;
        replay_.Restore(before);
        throw;
      }
    }
    tools::ReplayEntry selected;
    bool found = replay_.Find(id, &selected);
    for (std::size_t n = 0; n < entries.size(); ++n) {
      const auto& item = entries[n];
      Item(&state, std::to_string(item.id), item.name, item.spec.url);
      if (item.id == id) state.Set("selected", Value::Integer(n));
    }
    state.Set("total", Value::Integer(entries.size()));
    Field(&state, "name", found ? selected.name : text("name"));
    Field(&state, "method",
          found ? selected.spec.method : text("method", "GET"));
    Field(&state, "url", found ? selected.spec.url : text("url"));
    Field(&state, "headers",
          found ? Pretty(HeaderJson(selected.spec.headers))
                : text("headers", "[]"),
          "json");
    Field(&state, "body", found ? selected.spec.body : text("body"), "code");
    Actions(&state, {"get", "new", "save", "run", "delete"});
  } else if (feature == "websocket") {
    if (action == "run" || action == "connect" || action == "send") {
      auto messages = Parse(text("messages", "[]"));
      std::vector<std::string> send;
      if (messages.IsArray())
        for (const auto& item : messages.array)
          send.push_back(item.AsString(""));
      auto result = tools::ExecuteWebSocket(
          text("url"), send, 5000, ca_directory_, upstream_ca_pem_,
          tools::OutboundScope::kLocalNetwork);
      if (!result.ok) throw std::runtime_error(result.error);
      auto data = Value::Array();
      for (const auto& message : result.messages)
        data.Push(Value::String(message));
      output = json::Serialize(data);
    } else if (!get)
      throw std::runtime_error("unknown_websocket_action");
    Field(&state, "url", text("url"));
    Field(&state, "messages", text("messages", "[]"), "json");
    Actions(&state, {"get", "run"});
  } else if (feature == "mcp") {
    std::unique_lock<std::recursive_mutex> lock(control_);
    auto* settings = preferences_.Find("nativeMcp");
    if (!settings) {
      auto value = Value::Object();
      value.Set("enabled", Value::Bool(false));
      value.Set("port", Value::Integer(9127));
      preferences_.Set("nativeMcp", value);
      settings = preferences_.Find("nativeMcp");
    }
    if (action == "save_protection") {
      auto value = *settings;
      const bool redact = text("redactContent", "true") == "true";
      value.Set("redactContent", Value::Bool(redact));
      preferences_.Set("nativeMcp", value);
      SavePreferences();
      settings = preferences_.Find("nativeMcp");
    } else if (action == "start" || action == "run" || action == "save") {
      if (mcp_.running()) {
        lock.unlock();
        mcp_.Stop();
        lock.lock();
        settings = preferences_.Find("nativeMcp");
      }
      auto value = *settings;
      auto port = Number(fields, "port", 9127);
      try {
        port = std::stoll(text("port", "9127"));
      } catch (...) {
        throw std::runtime_error("invalid_mcp_port");
      }
      if (port < 0 || port > 65535)
        throw std::runtime_error("invalid_mcp_port");
      value.Set("port", Value::Integer(port));
      value.Set("token", Value::String(text("token", Text(value, "token"))));
      if (const auto* submitted = fields.Find("redactContent"))
        value.Set("redactContent",
                  Value::Bool(submitted->AsString("true") == "true"));
      else if (!value.Find("redactContent"))
        value.Set("redactContent",
                  Value::Bool(Boolean(preferences_, "mcpRedactEnabled", true)));
      value.Set("enabled", Value::Bool(true));
      preferences_.Set("nativeMcp", value);
      if (!StartMcp()) throw std::runtime_error("mcp_bind_failed");
      settings = preferences_.Find("nativeMcp");
    } else if (action == "stop") {
      lock.unlock();
      mcp_.Stop();
      lock.lock();
      settings = preferences_.Find("nativeMcp");
      settings->Set("enabled", Value::Bool(false));
      SavePreferences();
    } else if (action == "rotate") {
      bool running = mcp_.running();
      if (running) {
        lock.unlock();
        mcp_.Stop();
        lock.lock();
        settings = preferences_.Find("nativeMcp");
      }
      settings->Set("token", Value::String(""));
      if (running) {
        if (!StartMcp()) throw std::runtime_error("mcp_restart_failed");
      } else
        SavePreferences();
    } else if (!get)
      throw std::runtime_error("unknown_mcp_action");
    Field(&state, "port", std::to_string(Number(*settings, "port", 9127)));
    Field(&state, "token", Text(*settings, "token"), "secret");
    Field(&state, "redactContent",
          Boolean(*settings, "redactContent",
                  Boolean(preferences_, "mcpRedactEnabled", true))
              ? "true"
              : "false",
          "bool");
    state.Set("connected", Value::Bool(mcp_.running()));
    output = mcp_.running()
                 ? "http://127.0.0.1:" + std::to_string(mcp_.port()) + "/mcp"
                 : "stopped";
    Actions(&state, {"get", "start", "stop", "rotate", "save_protection"});
  } else if (feature == "javascript") {
    if (action == "run") {
      auto result = tools::RunScriptConsole(text("source"), root_);
      if (!result.ok) throw std::runtime_error(result.error);
      output = result.output;
      for (const auto& line : result.logs) output += "\n" + line;
    } else if (action != "reset" && !get)
      throw std::runtime_error("unknown_script_action");
    Field(&state, "source", action == "reset" ? "" : text("source"), "code");
    Actions(&state, {"get", "run", "reset"});
  } else if (feature == "xml" || feature == "compare" || feature == "text" ||
             feature == "unicode" || feature == "regexp" || feature == "aes" ||
             feature == "qr" || feature == "certificateHash" ||
             feature == "jsonTree") {
    if (!get && action != "run" && action != "generate" && action != "decode" &&
        action != "encode" && action != "format" && action != "minify")
      throw std::runtime_error("unknown_tool_action");
    auto input = text("input");
    std::string error;
    if (!get) {
      if (feature == "xml")
        output = tools::XmlFormat(input, &error);
      else if (feature == "compare")
        output = tools::CompareText(input, text("right"));
      else if (feature == "unicode")
        output = action == "decode" ? tools::UnicodeUnescape(input)
                                    : tools::UnicodeEscape(input);
      else if (feature == "regexp")
        output = tools::RegexpReplace(
            text("pattern"), input, text("replacement"),
            text("caseSensitive", "true") == "true", &error);
      else if (feature == "certificateHash")
        output = tools::CertificateSha256(input);
      else if (feature == "aes") {
        auto result = action == "decode"
                          ? tools::AesDecrypt(input, text("key"), text("iv"),
                                              text("mode", "CBC"),
                                              text("padding", "PKCS7"), 128)
                          : tools::AesEncrypt(input, text("key"), text("iv"),
                                              text("mode", "CBC"),
                                              text("padding", "PKCS7"), 128);
        if (!result.ok)
          error = result.error;
        else
          output = result.bytes;
      } else if (feature == "qr") {
        auto result = tools::GenerateQr(input);
        if (!result.ok)
          error = result.error;
        else {
          auto image = Value::Object();
          image.Set("size", Value::Integer(result.size));
          auto rows = Value::Array();
          for (const auto& row : result.rows) rows.Push(Value::String(row));
          image.Set("rows", rows);
          output = json::Serialize(image);
        }
      } else if (feature == "jsonTree") {
        auto result = tools::RunTool(
            action == "minify" ? "json.minify" : "json.format", input);
        if (!result.ok)
          error = result.error;
        else
          output = result.output;
      } else
        output = input;
      if (!error.empty()) throw std::runtime_error(error);
    }
    Field(&state, "input", input, "code");
    if (feature == "compare") Field(&state, "right", text("right"), "code");
    if (feature == "regexp") {
      Field(&state, "pattern", text("pattern"));
      Field(&state, "replacement", text("replacement"));
      Field(&state, "caseSensitive", text("caseSensitive", "true"), "bool");
    }
    if (feature == "aes") {
      Field(&state, "key", text("key"), "secret");
      Field(&state, "iv", text("iv"), "secret");
      Field(&state, "mode", text("mode", "CBC"));
      Field(&state, "padding", text("padding", "PKCS7"));
    }
    Actions(&state, {"get", "run"});
    if (feature == "unicode" || feature == "aes")
      Actions(&state, {"encode", "decode"});
  } else if (feature == "media") {
    // Media preview: validate the file the picker staged under the support
    // root and expose a file:// URI so ArkUI renders the real bytes. The
    // branch never writes, so a preview can never overwrite preferences.
    if (action != "get" && action != "pick")
      throw std::runtime_error("unknown_media_action");
    const std::string path = text("path");
    std::string token;
    if (!path.empty()) {
      std::error_code code;
      const auto base = std::filesystem::weakly_canonical(root_ + "/media", code);
      if (code) throw std::runtime_error("media_file_unavailable");
      const auto resolved = std::filesystem::weakly_canonical(path, code);
      if (code || !std::filesystem::is_regular_file(resolved, code) || code)
        throw std::runtime_error("media_file_unavailable");
      const auto relative = resolved.lexically_relative(base);
      if (relative.empty() || relative == "." ||
          relative.generic_string().rfind("../", 0) == 0 ||
          relative.generic_string() == "..")
        throw std::runtime_error("media_file_unavailable");
      const auto size = std::filesystem::file_size(resolved, code);
      if (code) throw std::runtime_error("media_file_unavailable");
      if (size > kMediaMaxBytes) throw std::runtime_error("media_file_too_large");
      auto extension = resolved.extension().string();
      std::transform(extension.begin(), extension.end(), extension.begin(),
                     [](unsigned char value) {
                       return static_cast<char>(std::tolower(value));
                     });
      token = MediaMime(extension);
      if (token.empty()) throw std::runtime_error("media_type_unsupported");
      output = "file://" + resolved.generic_string();
    }
    Field(&state, "path", path, "path");
    state.Set("token", Value::String(token));
    state.Set("total", Value::Integer(output.empty() ? 0 : 1));
    Actions(&state, {"get", "pick"});
  } else if (feature == "clientCertificates" ||
             feature == "history" ||
             feature == "favorites" || feature == "records" ||
             feature == "capture" || feature == "requestActions" ||
             feature == "remote" || feature == "highlight" ||
             feature == "settings" || feature == "network" ||
             feature == "preferences" || feature == "domains" ||
             feature == "apps" || feature == "reports" ||
             feature == "features" || feature == "about") {
    // Existing library/settings surfaces expose the actual native state; writes
    // are accepted only where a real persisted resource is available.
    std::lock_guard<std::recursive_mutex> lock(control_);
    if (feature == "features" || feature == "about") {
      if (action == "edit" && tools::FindFeature(Text(query, "item")))
        state.Set("route", Value::String(Text(query, "item")));
      else if (!get)
        throw std::runtime_error("readonly_feature");
      for (const auto& item : tools::Features())
        Item(&state, item.name, item.name, item.route);
      state.Set("total", Value::Integer(tools::Features().size()));
      output = "Aquascope native ArkTS/C++";
      Actions(&state, {"get"});
    } else if (feature == "capture" || feature == "records" ||
               feature == "requestActions") {
      if (!get) throw std::runtime_error("readonly_capture_list");
      output = capture_.Snapshot();
      Actions(&state, {"get"});
    } else if (feature == "favorites") {
      if (action == "import") {
        auto result = favorites_.Import(Parse(text("document")));
        if (!result.ok) throw std::runtime_error(result.error);
      } else if (action == "add_favorite") {
        // Store the captured request with its real headers and bodies so the
        // favorite stays usable after the capture session is cleared.
        const std::string id = Text(query, "requestId");
        if (id.empty()) throw std::runtime_error("invalid_request_id");
        uint64_t record_id = 0;
        for (const char ch : id) {
          if (ch < '0' || ch > '9') throw std::runtime_error("invalid_request_id");
          record_id = record_id * 10 + static_cast<uint64_t>(ch - '0');
        }
        query::RecordSummary summary;
        if (index_.Find(record_id, &summary) != query::QueryStatus::kOk)
          throw std::runtime_error("request_expired");
        const auto limit = static_cast<std::size_t>(capture::kFavoriteMaxPayloadBytes);
        capture::FavoriteRecord record;
        record.request_id = id;
        const std::string name = Text(query, "name");
        record.name = name.empty() ? summary.url : name;
        record.request = Value::Object();
        record.request.Set("_id", Value::String(id));
        record.request.Set("uri", Value::String(summary.url));
        record.request.Set("method", Value::String(summary.method));
        record.request.Set("headers", HeaderJson(summary.request_headers));
        std::string request_body;
        bodies_.Read(summary.request_body_id, 0,
                     std::min(limit, static_cast<std::size_t>(summary.request_bytes)),
                     &request_body);
        record.request.Set("body", Value::String(request_body));
        if (summary.status != 0 || summary.response_bytes > 0) {
          record.response = Value::Object();
          record.response.Set("status", Value::Integer(summary.status));
          record.response.Set("reason", Value::String(summary.reason));
          record.response.Set("headers", HeaderJson(summary.response_headers));
          std::string response_body;
          bodies_.Read(summary.response_body_id, 0,
                       std::min(limit, static_cast<std::size_t>(summary.response_bytes)),
                       &response_body);
          record.response.Set("body", Value::String(response_body));
          record.has_response = true;
        }
        const capture::FavoriteAddResult added = favorites_.Add(std::move(record));
        if (!added.ok)
          throw std::runtime_error(added.error.empty() ? "favorite_save_failed"
                                                       : added.error);
      } else if (action == "delete") {
        if (!favorites_.RemoveAt(Selection(query)))
          throw std::runtime_error("invalid_index");
      } else if (!get && action != "export")
        throw std::runtime_error("unknown_favorite_action");
      std::string error;
      if (!get && !favorites_.Save(root_ + "/favorites.json", &error))
        throw std::runtime_error(error);
      const auto& list = favorites_.items();
      for (std::size_t i = 0; i < std::min<std::size_t>(100, list.size()); ++i)
        Item(&state, std::to_string(i), list[i].name, list[i].request_id);
      state.Set("total", Value::Integer(list.size()));
      Field(&state, "document", text("document", "[]"), "json");
      if (action == "export") output = json::Serialize(favorites_.Export());
      Actions(&state, {"get", "import", "export", "delete", "add_favorite"});
    } else if (feature == "history") {
      std::lock_guard<std::mutex> guard(history_mutex_);
      capture::HistoryIndex index;
      std::string error;
      if (!history_.LoadIndex(&index, &error)) throw std::runtime_error(error);
      auto selected = Selection(query);
      bool valid = selected >= 0 &&
                   static_cast<std::size_t>(selected) < index.entries.size();
      if (action == "import") {
        std::vector<std::string> lines;
        if (!capture::HistoryCoordinator::ImportHarDocument(text("document"),
                                                            &lines, &error))
          throw std::runtime_error(error);
        capture::HistoryEntry entry;
        if (!history_.Materialize("import-" + std::to_string(NowMs()) + ".har",
                                  lines, NowMs(), &entry, &error))
          throw std::runtime_error(error);
        entry.name = capture::HistoryCoordinator::TimeName(entry.create_time_ms);
        index.entries.push_back(entry);
        if (!history_.CommitIndex(&index, &error))
          throw std::runtime_error(error);
      } else if (action == "delete") {
        if (!valid) throw std::runtime_error("history_not_found");
        const auto& path = index.entries[selected].path;
        auto expected =
            std::filesystem::path(root_ + "/history").lexically_normal();
        if (std::filesystem::path(path).lexically_normal().parent_path() !=
            expected)
          throw std::runtime_error("history_path_outside_support");
        if (!history_.Remove(path, NowMs(), &error))
          throw std::runtime_error(error);
        if (history_path_ == path) history_path_.clear();
        index.entries.erase(index.entries.begin() + selected);
        if (!history_.CommitIndex(&index, &error))
          throw std::runtime_error(error);
        valid = false;
      } else if (action == "edit" || action == "export") {
        if (!valid) throw std::runtime_error("history_not_found");
        auto page = capture::HistoryCoordinator::ReadArchivePage(
            index.entries[selected].path, Number(query, "offset", 0), 50);
        if (!page.ok()) throw std::runtime_error(page.error);
        auto rows = Value::Array();
        for (const auto& line : page.lines) rows.Push(Parse(line));
        output = Pretty(rows);
      } else if (!get)
        throw std::runtime_error("unknown_history_action");
      auto offset = static_cast<std::size_t>(
          std::max<int64_t>(0, Number(query, "offset", 0)));
      offset = std::min(offset, index.entries.size());
      for (auto n = offset; n < std::min(index.entries.size(), offset + 100);
           ++n)
        Item(&state, std::to_string(n), index.entries[n].name,
             std::to_string(index.entries[n].request_length) + " requests");
      state.Set("offset", Value::Integer(offset));
      state.Set("total", Value::Integer(index.entries.size()));
      if (valid) state.Set("selected", Value::Integer(selected));
      Field(&state, "document", text("document", "{\"log\":{\"entries\":[]}}"),
            "json");
      Actions(&state, {"get", "import", "export", "delete"});
    } else if (feature == "settings" || feature == "network" ||
               feature == "domains" || feature == "apps") {
      if (action == "save" || action == "import") {
        auto candidate = Parse(text("document"));
        if (!candidate.IsObject())
          throw std::runtime_error("config_not_object");
        auto merged = config_;
        for (const auto& pair : candidate.object)
          merged.Set(pair.first, pair.second);
        auto normalized = storage::LoadConfig(json::Serialize(merged),
                                              {false, "localhost,127.0.0.1"});
        if (normalized.status != storage::ConfigLoadStatus::kOk)
          throw std::runtime_error(normalized.error);
        const bool changed =
            Number(normalized.normalized, "port") != Number(config_, "port");
        if (changed && capture_.capturing())
          throw std::runtime_error("stop_capture_before_changing_port");
        // Settings own one document. Re-committing every rule document,
        // re-validating the rule snapshot and re-syncing MCP rules for a port
        // or theme change is pure work: only persist when the normalized
        // configuration actually differs from the live one.
        if (json::Serialize(normalized.normalized) != json::Serialize(config_)) {
          auto before = config_;
          config_ = normalized.normalized;
          std::string error;
          if (!CommitConfig(&error)) {
            config_ = before;
            throw std::runtime_error(error);
          }
          if (changed && capture_.listening()) capture_.Stop();
        }
      } else if (!get && action != "export")
        throw std::runtime_error("unknown_config_action");
      Field(&state, "document", Pretty(config_), "json");
      if (action == "export") output = json::Serialize(config_);
      Actions(&state, {"get", "save", "import", "export"});
    } else {
      auto file = feature == "history"              ? "histories.json"
                  : feature == "clientCertificates" ? "client_certificates.json"
                  : feature == "reports"            ? "report_servers.json"
                  : feature == "remote"             ? "remote_devices.json"
                                                    : "ui_config.json";
      auto data = ReadDocument(root_ + "/" + file, Value::Object());
      if (feature == "preferences") data = preferences_;
      if (action == "save" || action == "import") {
        auto candidate = Parse(text("document"));
        if (!candidate.IsObject() && std::string(file) == "ui_config.json")
          throw std::runtime_error("preferences_not_object");
        if (std::string(file) == "ui_config.json") {
          auto before = preferences_;
          for (const auto& pair : candidate.object)
            preferences_.Set(pair.first, pair.second);
          try { SavePreferences(); }
          catch (...) { preferences_ = before; throw; }
          data = preferences_;
        } else if (json::Serialize(candidate) != json::Serialize(data)) {
          if (!storage::AtomicWriteFile(root_ + "/" + file,
                                        json::Serialize(candidate), false)
                   .ok())
            throw std::runtime_error("settings_write_failed");
          data = candidate;
        }
      } else if (!get && action != "export")
        throw std::runtime_error("unknown_settings_action");
      Field(&state, "document", Pretty(data), "json");
      if (action == "export") output = json::Serialize(data);
      Actions(&state, {"get", "save", "import", "export"});
    }
  } else
    throw std::runtime_error("unknown_feature");
  if (output.size() > 512u * 1024u)
    throw std::runtime_error("feature_output_limit");
  state.Set("output", Value::String(output));
  return json::Serialize(state);
}
}  // namespace aquascope::runtime
