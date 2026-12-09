#include "hosts.h"

#include "../common/match.h"

namespace aquascope::interceptors {
namespace {

std::string UrlHost(const std::string& url, std::size_t* begin,
                    std::size_t* end) {
  std::size_t start = 0;
  const std::size_t scheme = url.find("://");
  if (scheme != std::string::npos) {
    start = scheme + 3;
  }
  std::size_t stop = url.find('/', start);
  if (stop == std::string::npos) {
    stop = url.size();
  }
  std::size_t authority = start;
  const std::size_t at = url.find('@', start);
  if (at != std::string::npos && at < stop) {
    authority = at + 1;
  }
  if (authority < stop && url[authority] == '[') {
    const std::size_t close = url.find(']', authority);
    if (close != std::string::npos && close < stop) {
      *begin = authority + 1;
      *end = close;
      return url.substr(authority + 1, close - authority - 1);
    }
  }
  std::size_t colon = url.find(':', authority);
  if (colon == std::string::npos || colon > stop) {
    colon = stop;
  }
  *begin = authority;
  *end = colon;
  return url.substr(authority, colon - authority);
}

}  // namespace

bool HostsTable::Load(const json::Value& document, HostsTable* out,
                      std::string* error) {
  if (out == nullptr) {
    if (error != nullptr) {
      *error = "null_output";
    }
    return false;
  }
  if (!document.IsObject()) {
    if (error != nullptr) {
      *error = "invalid_hosts_document";
    }
    return false;
  }
  HostsTable table;
  const json::Value* enabled = document.Find("enabled");
  table.enabled_ = enabled == nullptr || enabled->AsBool(true);
  const json::Value* list = document.Find("list");
  if (list != nullptr && list->IsArray()) {
    for (const json::Value& item : list->array) {
      if (!item.IsObject()) {
        continue;
      }
      HostsEntry entry;
      const json::Value* id = item.Find("id");
      const json::Value* parent = item.Find("parent");
      const json::Value* host = item.Find("host");
      const json::Value* address = item.Find("toAddress");
      const json::Value* item_enabled = item.Find("enabled");
      const json::Value* folder = item.Find("isFolder");
      entry.id = id != nullptr ? id->AsString("") : "";
      entry.parent = parent != nullptr ? parent->AsString("") : "";
      entry.host = host != nullptr ? host->AsString("") : "";
      entry.to_address = address != nullptr ? address->AsString("") : "";
      entry.enabled =
          item_enabled == nullptr || item_enabled->AsBool(true);
      entry.is_folder = folder != nullptr && folder->AsBool(false);
      table.entries_.push_back(entry);
    }
  }
  *out = std::move(table);
  return true;
}

void HostsTable::Add(HostsEntry entry) {
  entries_.push_back(std::move(entry));
}

std::string HostsTable::Resolve(const std::string& host) const {
  if (!enabled_ || host.empty()) {
    return {};
  }
  for (const HostsEntry& entry : entries_) {
    if (!entry.enabled || entry.is_folder || !entry.parent.empty()) {
      continue;
    }
    const common::MatchResult match = common::MatchHostWildcard(entry.host, host);
    if (match.matched) {
      return entry.to_address;
    }
  }
  for (const HostsEntry& folder : entries_) {
    if (!folder.enabled || !folder.is_folder || !folder.parent.empty()) {
      continue;
    }
    for (const HostsEntry& entry : entries_) {
      if (!entry.enabled || entry.is_folder || entry.parent != folder.id) {
        continue;
      }
      const common::MatchResult match =
          common::MatchHostWildcard(entry.host, host);
      if (match.matched) {
        return entry.to_address;
      }
    }
  }
  return {};
}

std::string ReplaceUrlHost(const std::string& url, const std::string& host) {
  std::size_t begin = 0;
  std::size_t end = 0;
  UrlHost(url, &begin, &end);
  if (end <= begin) {
    return url;
  }
  std::string result;
  result.reserve(url.size() + host.size());
  result.append(url, 0, begin);
  result.append(host);
  result.append(url, end, std::string::npos);
  return result;
}

HostsInterceptor::HostsInterceptor(HostsTable table)
    : table_(std::move(table)) {}

bool HostsInterceptor::Run(Hook hook, Exchange* exchange, std::string* error) {
  (void)error;
  if (exchange == nullptr || hook != Hook::kPreConnect) {
    return false;
  }
  std::size_t begin = 0;
  std::size_t end = 0;
  if (exchange->connect_url.empty()) {
    exchange->connect_url = exchange->url;
  }
  const std::string host = UrlHost(exchange->connect_url, &begin, &end);
  if (host.empty()) {
    return false;
  }
  const std::string address = table_.Resolve(host);
  if (address.empty()) {
    return false;
  }
  exchange->connect_url = ReplaceUrlHost(exchange->connect_url, address);
  return false;
}

}  // namespace aquascope::interceptors