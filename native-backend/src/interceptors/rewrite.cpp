#include "rewrite.h"

#include <cctype>
#include <fstream>
#include <regex>
#include <sstream>

#include "../common/match.h"

namespace aquascope::interceptors {
namespace {

std::string Lower(std::string value) {
  for (char& ch : value) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return value;
}

std::size_t HeaderIndex(const std::vector<aquascope::http1::Header>& headers,
                        const std::string& name) {
  const std::string lower = Lower(name);
  for (std::size_t index = 0; index < headers.size(); ++index) {
    if (Lower(headers[index].name) == lower) {
      return index;
    }
  }
  return std::string::npos;
}

void RemoveHeader(std::vector<aquascope::http1::Header>* headers,
                  const std::string& name) {
  const std::string lower = Lower(name);
  std::vector<aquascope::http1::Header> kept;
  kept.reserve(headers->size());
  for (const auto& header : *headers) {
    if (Lower(header.name) != lower) {
      kept.push_back(header);
    }
  }
  *headers = std::move(kept);
}

void SetHeader(std::vector<aquascope::http1::Header>* headers,
               const std::string& name, const std::string& value) {
  RemoveHeader(headers, name);
  headers->push_back({name, value});
}

void SetContentLength(std::vector<aquascope::http1::Header>* headers,
                      std::size_t length) {
  RemoveHeader(headers, "Content-Length");
  headers->push_back({"Content-Length", std::to_string(length)});
}

std::string UrlPath(const std::string& url) {
  const std::size_t scheme = url.find("://");
  std::size_t start = 0;
  if (scheme != std::string::npos) {
    start = scheme + 3;
    const std::size_t slash = url.find('/', start);
    if (slash == std::string::npos) {
      return "/";
    }
    start = slash;
  }
  const std::size_t query = url.find('?', start);
  if (query == std::string::npos) {
    return url.substr(start);
  }
  return url.substr(start, query - start);
}

std::string UrlQuery(const std::string& url) {
  const std::size_t query = url.find('?');
  if (query == std::string::npos) {
    return {};
  }
  return url.substr(query + 1);
}

std::string RebuildUrl(const std::string& url, const std::string& path,
                       bool has_query, const std::string& query) {
  std::string prefix;
  const std::size_t scheme = url.find("://");
  if (scheme != std::string::npos) {
    const std::size_t slash = url.find('/', scheme + 3);
    prefix = slash == std::string::npos ? url : url.substr(0, slash);
  }
  std::string result = prefix;
  if (path.empty() || path[0] != '/') {
    result.push_back('/');
  }
  result.append(path.empty() ? std::string("/") : path);
  if (has_query && !query.empty()) {
    result.push_back('?');
    result.append(query);
  }
  return result;
}

std::string EscapeRegex(const std::string& pattern) {
  static const std::string kSpecial = R"(\.^$|()[]{}+?*)";
  std::string escaped;
  escaped.reserve(pattern.size());
  for (const char ch : pattern) {
    if (kSpecial.find(ch) != std::string::npos) {
      escaped.push_back('\\');
    }
    escaped.push_back(ch);
  }
  return escaped;
}

std::regex BuildRegex(const std::string& pattern, bool use_regex,
                      bool case_sensitive, bool* ok) {
  *ok = true;
  const auto flags = std::regex::ECMAScript |
                     (case_sensitive ? std::regex::flag_type{}
                                     : std::regex::flag_type(std::regex::icase));
  if (use_regex) {
    try {
      return std::regex(pattern, flags);
    } catch (const std::regex_error&) {
    }
  }
  try {
    return std::regex(EscapeRegex(pattern), flags);
  } catch (const std::regex_error&) {
    *ok = false;
    return std::regex();
  }
}

std::string ReplaceAll(const std::string& input, const std::string& pattern,
                       const std::string& replacement, bool use_regex,
                       bool case_sensitive) {
  bool ok = false;
  const std::regex compiled = BuildRegex(pattern, use_regex, case_sensitive, &ok);
  if (!ok) {
    return input;
  }
  try {
    return std::regex_replace(input, compiled, replacement);
  } catch (const std::regex_error&) {
    return input;
  }
}


std::string DecodeComponent(const std::string& input) {
  std::string output;
  output.reserve(input.size());
  for (std::size_t index = 0; index < input.size(); ++index) {
    const char ch = input[index];
    if (ch == '+') {
      output.push_back(' ');
      continue;
    }
    if (ch == '%' && index + 2 < input.size() &&
        std::isxdigit(static_cast<unsigned char>(input[index + 1])) &&
        std::isxdigit(static_cast<unsigned char>(input[index + 2]))) {
      const auto hex = [](char value) {
        if (value >= '0' && value <= '9') {
          return value - '0';
        }
        return std::tolower(static_cast<unsigned char>(value)) - 'a' + 10;
      };
      output.push_back(static_cast<char>(hex(input[index + 1]) * 16 +
                                         hex(input[index + 2])));
      index += 2;
      continue;
    }
    output.push_back(ch);
  }
  return output;
}

std::string EncodeComponent(const std::string& input) {
  static const char* kHex = "0123456789ABCDEF";
  std::string output;
  output.reserve(input.size());
  for (const char ch : input) {
    const unsigned char value = static_cast<unsigned char>(ch);
    if (std::isalnum(value) || ch == '-' || ch == '_' || ch == '.' ||
        ch == '!' || ch == '~' || ch == '*' || ch == '\'' || ch == '(' ||
        ch == ')') {
      output.push_back(ch);
      continue;
    }
    output.push_back('%');
    output.push_back(kHex[value >> 4]);
    output.push_back(kHex[value & 0x0f]);
  }
  return output;
}

struct QueryParameter {
  std::string key;
  std::string value;
};

std::vector<QueryParameter> ParseQuery(const std::string& query) {
  std::vector<QueryParameter> parameters;
  std::size_t position = 0;
  while (position <= query.size()) {
    const std::size_t ampersand = query.find('&', position);
    const std::string part =
        query.substr(position, ampersand == std::string::npos
                                   ? std::string::npos
                                   : ampersand - position);
    if (!part.empty()) {
      const std::size_t equal = part.find('=');
      QueryParameter parameter;
      parameter.key = DecodeComponent(part.substr(0, equal));
      parameter.value = equal == std::string::npos
                            ? std::string()
                            : DecodeComponent(part.substr(equal + 1));
      parameters.push_back(parameter);
    }
    if (ampersand == std::string::npos) {
      break;
    }
    position = ampersand + 1;
  }
  return parameters;
}

std::string SerializeQuery(const std::vector<QueryParameter>& parameters) {
  std::string query;
  for (std::size_t index = 0; index < parameters.size(); ++index) {
    if (index != 0) {
      query.push_back('&');
    }
    query.append(parameters[index].key);
    query.push_back('=');
    query.append(EncodeComponent(parameters[index].value));
  }
  return query;
}

void SetQueryParameter(std::vector<QueryParameter>* parameters,
                       const std::string& key, const std::string& value) {
  for (auto& parameter : *parameters) {
    if (parameter.key == key) {
      parameter.value = value;
      return;
    }
  }
  parameters->push_back({key, value});
}


bool ReadFile(const std::string& path, std::string* out) {
  std::ifstream stream(path, std::ios::binary);
  if (!stream) {
    return false;
  }
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  *out = buffer.str();
  return true;
}

RewriteRuleKind ParseRuleKind(const std::string& name) {
  if (name == "requestReplace") {
    return RewriteRuleKind::kRequestReplace;
  }
  if (name == "responseReplace") {
    return RewriteRuleKind::kResponseReplace;
  }
  if (name == "responseUpdate") {
    return RewriteRuleKind::kResponseUpdate;
  }
  if (name == "redirect") {
    return RewriteRuleKind::kRedirect;
  }
  return RewriteRuleKind::kRequestUpdate;
}

RewriteItemKind ParseItemKind(const std::string& name) {
  if (name == "redirect") {
    return RewriteItemKind::kRedirect;
  }
  if (name == "replaceRequestLine") {
    return RewriteItemKind::kReplaceRequestLine;
  }
  if (name == "replaceRequestHeader") {
    return RewriteItemKind::kReplaceRequestHeader;
  }
  if (name == "replaceRequestBody") {
    return RewriteItemKind::kReplaceRequestBody;
  }
  if (name == "replaceResponseStatus") {
    return RewriteItemKind::kReplaceResponseStatus;
  }
  if (name == "replaceResponseHeader") {
    return RewriteItemKind::kReplaceResponseHeader;
  }
  if (name == "replaceResponseBody") {
    return RewriteItemKind::kReplaceResponseBody;
  }
  if (name == "addQueryParam") {
    return RewriteItemKind::kAddQueryParam;
  }
  if (name == "removeQueryParam") {
    return RewriteItemKind::kRemoveQueryParam;
  }
  if (name == "updateQueryParam") {
    return RewriteItemKind::kUpdateQueryParam;
  }
  if (name == "addHeader") {
    return RewriteItemKind::kAddHeader;
  }
  if (name == "removeHeader") {
    return RewriteItemKind::kRemoveHeader;
  }
  if (name == "updateHeader") {
    return RewriteItemKind::kUpdateHeader;
  }
  return RewriteItemKind::kUpdateBody;
}

RewriteItem ParseItem(const json::Value& document) {
  RewriteItem item;
  if (!document.IsObject()) {
    return item;
  }
  const json::Value* type = document.Find("type");
  if (type == nullptr) type = document.Find("op");
  const json::Value* enabled = document.Find("enabled");
  item.kind = ParseItemKind(type != nullptr ? type->AsString("") : "");
  item.enabled = enabled == nullptr || enabled->AsBool(true);
  const json::Value* values = document.Find("values");
  if (values == nullptr) values = &document;
  if (!values->IsObject()) return item;
  const auto string_value = [values](const std::string& key) {
    const json::Value* value = values->Find(key);
    return value != nullptr ? value->AsString("") : std::string();
  };
  item.key = string_value("key");
  item.value = string_value("value");
  item.redirect_url = string_value("redirectUrl");
  if(item.redirect_url.empty())item.redirect_url=string_value("target_url");
  item.method = string_value("method");
  item.path = string_value("path");
  item.query_param = string_value("queryParam");
  item.body = string_value("body");
  item.body_type = string_value("bodyType");
  item.body_file = string_value("bodyFile");
  const json::Value* use_regex = values->Find("useRegex");
  if(use_regex==nullptr)use_regex=values->Find("use_regex");
  item.use_regex = use_regex == nullptr || use_regex->AsBool(true);
  const json::Value* status = values->Find("statusCode");
  if(status==nullptr)status=values->Find("status_code");
  item.status_code = status != nullptr ? static_cast<int>(status->AsInt(0)) : 0;
  const json::Value* headers = values->Find("headers");
  if (headers != nullptr && headers->IsObject()) {
    for (const auto& entry : headers->object) {
      if (entry.second.IsString()) {
        item.headers.push_back({entry.first, entry.second.string_value});
      } else if (entry.second.IsArray()) {
        for (const json::Value& value : entry.second.array) {
          item.headers.push_back({entry.first, value.AsString("")});
        }
      }
    }
  }
  return item;
}

}  // namespace

bool RewriteTable::Load(
    const json::Value& document,
    const std::function<bool(const std::string& path, json::Value* out,
                             std::string* error)>& loader,
    std::string* error) {
  if (!document.IsObject()) {
    if (error != nullptr) {
      *error = "invalid_rewrite_document";
    }
    return false;
  }
  RewriteTable table;
  const json::Value* enabled = document.Find("enabled");
  table.enabled_ = enabled == nullptr || enabled->AsBool(true);
  const json::Value* rules = document.Find("rules");
  if (rules == nullptr) rules = document.Find("list");
  if (rules != nullptr && rules->IsArray()) {
    for (const json::Value& element : rules->array) {
      if (!element.IsObject()) {
        continue;
      }
      RewriteRule rule;
      const json::Value* name = element.Find("name");
      const json::Value* url = element.Find("url");
      const json::Value* type = element.Find("type");
      const json::Value* method = element.Find("method");
      const json::Value* rule_enabled = element.Find("enabled");
      const json::Value* rewrite_path = element.Find("rewritePath");
      rule.name = name != nullptr ? name->AsString("") : "";
      rule.url = url != nullptr ? url->AsString("") : "";
      rule.kind = ParseRuleKind(type != nullptr ? type->AsString("") : "");
      rule.method = method != nullptr ? method->AsString("") : "";
      rule.enabled = rule_enabled == nullptr || rule_enabled->AsBool(true);
      rule.rewrite_path =
          rewrite_path != nullptr ? rewrite_path->AsString("") : "";
      const json::Value* inline_items = element.Find("items");
      if (inline_items != nullptr && inline_items->IsArray()) {
        for (const auto& item : inline_items->array) rule.items.push_back(ParseItem(item));
      }
      if (inline_items == nullptr && !rule.rewrite_path.empty() && loader) {
        json::Value loaded;
        std::string load_error;
        if (!loader(rule.rewrite_path, &loaded, &load_error)) {
          if (error != nullptr) {
            *error = load_error.empty() ? "rewrite_item_load_failed"
                                        : load_error;
          }
          return false;
        }
        if (loaded.IsArray()) {
          for (const json::Value& item : loaded.array) {
            rule.items.push_back(ParseItem(item));
          }
        }
      }
      table.rules_.push_back(std::move(rule));
    }
  }
  *this = std::move(table);
  return true;
}

void RewriteTable::AddRule(RewriteRule rule) { rules_.push_back(std::move(rule)); }

const RewriteRule* RewriteTable::Find(
    const std::string& url, const std::vector<RewriteRuleKind>& kinds) const {
  if (!enabled_ || url.empty()) {
    return nullptr;
  }
  for (const RewriteRule& rule : rules_) {
    if (!rule.enabled) {
      continue;
    }
    bool wanted = false;
    for (const RewriteRuleKind kind : kinds) {
      if (rule.kind == kind) {
        wanted = true;
        break;
      }
    }
    if (!wanted) {
      continue;
    }
    if (common::MatchUrl(rule.url, url).matched) {
      return &rule;
    }
  }
  return nullptr;
}

const RewriteRule* RewriteTable::FindRedirect(const std::string& url) const {
  return Find(url, {RewriteRuleKind::kRedirect});
}

std::string RewriteRedirect(const RewriteRule& rule,
                            const environment::Config& env,
                            const std::string& url) {
  const RewriteItem* selected = nullptr;
  for (const RewriteItem& item : rule.items) {
    if (item.enabled && item.kind == RewriteItemKind::kRedirect) {
      selected = &item;
      break;
    }
  }
  if (selected == nullptr) {
    return {};
  }
  std::string redirect = selected->redirect_url;
  if (rule.url.find('*') != std::string::npos &&
      redirect.find('*') != std::string::npos) {
    std::string rule_url = rule.url;
    std::size_t position = 0;
    while ((position = rule_url.find('*', position)) != std::string::npos) {
      rule_url.erase(position, 1);
    }
    std::string replaced = url;
    position = 0;
    while ((position = replaced.find(rule_url, position)) != std::string::npos) {
      replaced.erase(position, rule_url.size());
    }
    position = 0;
    while ((position = redirect.find('*', position)) != std::string::npos) {
      redirect.replace(position, 1, replaced);
      position += replaced.size();
    }
  }
  return environment::Render(env, redirect);
}

RewriteInterceptor::RewriteInterceptor(RewriteTable table,
                                       environment::Config env)
    : table_(std::move(table)), env_(std::move(env)) {}

std::string RewriteInterceptor::RedirectFor(const std::string& url) const {
  const RewriteRule* rule = table_.FindRedirect(url);
  if (rule == nullptr) {
    return {};
  }
  return RewriteRedirect(*rule, env_, url);
}

bool RewriteInterceptor::Run(Hook hook, Exchange* exchange,
                             std::string* error) {
  if (exchange == nullptr) {
    return false;
  }
  try {
    if (hook == Hook::kOnRequest) {
      const RewriteRule* rule = table_.Find(
          exchange->url,
          {RewriteRuleKind::kRequestReplace, RewriteRuleKind::kRequestUpdate});
      if (rule != nullptr) {
        ApplyRequest(*rule, exchange);
      }
    } else if (hook == Hook::kOnResponse) {
      const RewriteRule* rule = table_.Find(
          exchange->url,
          {RewriteRuleKind::kResponseReplace, RewriteRuleKind::kResponseUpdate});
      if (rule != nullptr) {
        ApplyResponse(*rule, exchange);
      }
    }
  } catch (const std::exception& exception) {
    if (error != nullptr) {
      *error = std::string("rewrite_error:") + exception.what();
    }
    exchange->error += "rewrite_error;";
  }
  return false;
}

void RewriteInterceptor::ApplyRequest(const RewriteRule& rule,
                                      Exchange* exchange) {
  for (const RewriteItem& raw : rule.items) {
    if (!raw.enabled) {
      continue;
    }
    const RewriteItem item = raw;
    const std::string value = environment::Render(env_, item.value);
    if (rule.kind == RewriteRuleKind::kRequestReplace) {
      if (item.kind == RewriteItemKind::kReplaceRequestLine) {
        if (!item.method.empty()) {
          exchange->method = item.method;
        }
        std::string path = UrlPath(exchange->url);
        std::string query = UrlQuery(exchange->url);
        bool has_query = exchange->url.find('?') != std::string::npos;
        if (!item.path.empty()) {
          path = environment::Render(env_, item.path);
        }
        if (!item.query_param.empty()) {
          query = environment::Render(env_, item.query_param);
          has_query = true;
        }
        exchange->url = RebuildUrl(exchange->url, path, has_query, query);
        continue;
      }
      if (item.kind == RewriteItemKind::kReplaceRequestHeader) {
        std::vector<std::pair<std::string, std::vector<std::string>>> groups;
        for (const auto& header : item.headers) {
          auto found = groups.begin();
          while (found != groups.end() &&
                 Lower(found->first) != Lower(header.name)) {
            ++found;
          }
          if (found == groups.end()) {
            groups.push_back({header.name, {header.value}});
          } else {
            found->second.push_back(header.value);
          }
        }
        for (const auto& group : groups) {
          RemoveHeader(&exchange->request_headers, group.first);
          for (const auto& header_value : group.second) {
            exchange->request_headers.push_back(
                {group.first, environment::Render(env_, header_value)});
          }
        }
        continue;
      }
      if (item.kind == RewriteItemKind::kReplaceRequestBody) {
        std::string body;
        if (item.body_type == "file") {
          if (!ReadFile(item.body_file, &body)) {
            continue;
          }
        } else {
          body = environment::Render(env_, item.body);
        }
        exchange->request_body = body;
        RemoveHeader(&exchange->request_headers, "Content-Encoding");
        SetContentLength(&exchange->request_headers, body.size());
        continue;
      }
      continue;
    }

    if (item.kind == RewriteItemKind::kAddQueryParam) {
      std::vector<QueryParameter> parameters = ParseQuery(UrlQuery(exchange->url));
      SetQueryParameter(&parameters, item.key, value);
      exchange->url = RebuildUrl(exchange->url, UrlPath(exchange->url), true,
                                 SerializeQuery(parameters));
      continue;
    }
    if (item.kind == RewriteItemKind::kRemoveQueryParam) {
      std::vector<QueryParameter> parameters = ParseQuery(UrlQuery(exchange->url));
      if (!item.value.empty()) {
        bool matched = false;
        for (const auto& parameter : parameters) {
          if (parameter.key == item.key &&
              common::MatchUrl(item.value, parameter.value).matched) {
            matched = true;
            break;
          }
        }
        if (!matched) {
          continue;
        }
      }
      std::vector<QueryParameter> kept;
      for (const auto& parameter : parameters) {
        if (parameter.key != item.key) {
          kept.push_back(parameter);
        }
      }
      exchange->url = RebuildUrl(exchange->url, UrlPath(exchange->url), true,
                                 SerializeQuery(kept));
      continue;
    }
    if (item.kind == RewriteItemKind::kUpdateQueryParam) {
      if (item.key.empty()) {
        continue;
      }
      std::vector<QueryParameter> parameters = ParseQuery(UrlQuery(exchange->url));
      bool changed = false;
      for (auto& parameter : parameters) {
        const std::string line = parameter.key + "=" + parameter.value;
        if (!common::MatchUrl(item.key, line).matched) {
          continue;
        }
        const std::string replaced = ReplaceAll(line, item.key, value,
                                                item.use_regex, true);
        const std::size_t equal = replaced.find('=');
        const std::string new_key = replaced.substr(0, equal);
        const std::string new_value =
            equal == std::string::npos ? std::string() : replaced.substr(equal + 1);
        if (new_key != parameter.key) {
          const std::string old_key = parameter.key;
          parameter.key = new_key;
          parameter.value = new_value;
          std::vector<QueryParameter> kept;
          for (const auto& entry : parameters) {
            if (entry.key != old_key || &entry == &parameter) {
              kept.push_back(entry);
            }
          }
        } else {
          parameter.value = new_value;
        }
        changed = true;
        break;
      }
      if (changed) {
        exchange->url = RebuildUrl(exchange->url, UrlPath(exchange->url), true,
                                   SerializeQuery(parameters));
      }
      continue;
    }
    if (item.kind == RewriteItemKind::kUpdateBody) {
      exchange->request_body =
          ReplaceAll(exchange->request_body, item.key, value, item.use_regex,
                     true);
      RemoveHeader(&exchange->request_headers, "Content-Encoding");
      SetContentLength(&exchange->request_headers, exchange->request_body.size());
      continue;
    }
    if (item.kind == RewriteItemKind::kAddHeader) {
      SetHeader(&exchange->request_headers, item.key, value);
      continue;
    }
    if (item.kind == RewriteItemKind::kRemoveHeader) {
      if (!item.value.empty()) {
        const std::size_t index = HeaderIndex(exchange->request_headers, item.key);
        if (index == std::string::npos) {
          continue;
        }
        if (!common::MatchUrl(item.value, exchange->request_headers[index].value)
                 .matched) {
          continue;
        }
      }
      RemoveHeader(&exchange->request_headers, item.key);
      continue;
    }
    if (item.kind == RewriteItemKind::kUpdateHeader) {
      if (item.key.empty()) {
        continue;
      }
      std::vector<aquascope::http1::Header> updated;
      for (const auto& header : exchange->request_headers) {
        if (Lower(header.name) == "content-length") {
          updated.push_back(header);
          continue;
        }
        const std::string line = header.name + ": " + header.value;
        if (!common::MatchUrl(item.key, line).matched) {
          updated.push_back(header);
          continue;
        }
        const std::string replaced =
            ReplaceAll(line, item.key, value, item.use_regex, false);
        const std::size_t colon = replaced.find(':');
        const std::string name = replaced.substr(0, colon);
        const std::string header_value =
            colon == std::string::npos ? std::string() : replaced.substr(colon + 1);
        const std::string trimmed =
            header_value.empty() || header_value[0] != ' '
                ? header_value
                : header_value.substr(1);
        bool replaced_existing = false;
        for (auto& candidate : updated) {
          if (candidate.name == name) {
            candidate.value = trimmed;
            replaced_existing = true;
            break;
          }
        }
        if (!replaced_existing) {
          updated.push_back({name, trimmed});
        }
      }
      exchange->request_headers = std::move(updated);
    }
  }
}

void RewriteInterceptor::ApplyResponse(const RewriteRule& rule,
                                       Exchange* exchange) {
  for (const RewriteItem& raw : rule.items) {
    if (!raw.enabled) {
      continue;
    }
    const RewriteItem& item = raw;
    const std::string value = environment::Render(env_, item.value);
    if (rule.kind == RewriteRuleKind::kResponseReplace) {
      if (item.kind == RewriteItemKind::kReplaceResponseStatus) {
        if (item.status_code != 0) {
          exchange->status = item.status_code;
        }
        continue;
      }
      if (item.kind == RewriteItemKind::kReplaceResponseHeader) {
        std::vector<std::pair<std::string, std::vector<std::string>>> groups;
        for (const auto& header : item.headers) {
          auto found = groups.begin();
          while (found != groups.end() &&
                 Lower(found->first) != Lower(header.name)) {
            ++found;
          }
          if (found == groups.end()) {
            groups.push_back({header.name, {header.value}});
          } else {
            found->second.push_back(header.value);
          }
        }
        for (const auto& group : groups) {
          RemoveHeader(&exchange->response_headers, group.first);
          for (const auto& header_value : group.second) {
            exchange->response_headers.push_back(
                {group.first, environment::Render(env_, header_value)});
          }
        }
        continue;
      }
      if (item.kind == RewriteItemKind::kReplaceResponseBody) {
        std::string body;
        if (item.body_type == "file") {
          if (!ReadFile(item.body_file, &body)) {
            continue;
          }
        } else {
          body = environment::Render(env_, item.body);
        }
        exchange->response_body = body;
        RemoveHeader(&exchange->response_headers, "Content-Encoding");
        SetContentLength(&exchange->response_headers, body.size());
        continue;
      }
      continue;
    }

    if (item.kind == RewriteItemKind::kUpdateBody) {
      exchange->response_body =
          ReplaceAll(exchange->response_body, item.key, value, item.use_regex,
                     true);
      RemoveHeader(&exchange->response_headers, "Content-Encoding");
      SetContentLength(&exchange->response_headers,
                       exchange->response_body.size());
      continue;
    }
    if (item.kind == RewriteItemKind::kAddHeader) {
      SetHeader(&exchange->response_headers, item.key, value);
      continue;
    }
    if (item.kind == RewriteItemKind::kRemoveHeader) {
      if (!item.value.empty()) {
        const std::size_t index =
            HeaderIndex(exchange->response_headers, item.key);
        if (index == std::string::npos) {
          continue;
        }
        if (!common::MatchUrl(item.value, exchange->response_headers[index].value)
                 .matched) {
          continue;
        }
      }
      RemoveHeader(&exchange->response_headers, item.key);
      continue;
    }
    if (item.kind == RewriteItemKind::kUpdateHeader) {
      if (item.key.empty()) {
        continue;
      }
      std::vector<aquascope::http1::Header> updated;
      for (const auto& header : exchange->response_headers) {
        if (Lower(header.name) == "content-length") {
          updated.push_back(header);
          continue;
        }
        const std::string line = header.name + ": " + header.value;
        if (!common::MatchUrl(item.key, line).matched) {
          updated.push_back(header);
          continue;
        }
        const std::string replaced =
            ReplaceAll(line, item.key, value, item.use_regex, false);
        const std::size_t colon = replaced.find(':');
        const std::string name = replaced.substr(0, colon);
        const std::string header_value =
            colon == std::string::npos ? std::string() : replaced.substr(colon + 1);
        const std::string trimmed =
            header_value.empty() || header_value[0] != ' '
                ? header_value
                : header_value.substr(1);
        bool replaced_existing = false;
        for (auto& candidate : updated) {
          if (candidate.name == name) {
            candidate.value = trimmed;
            replaced_existing = true;
            break;
          }
        }
        if (!replaced_existing) {
          updated.push_back({name, trimmed});
        }
      }
      exchange->response_headers = std::move(updated);
    }
  }
}

}  // namespace aquascope::interceptors
