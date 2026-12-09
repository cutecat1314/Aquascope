#include "block.h"

#include "../common/match.h"

namespace aquascope::interceptors {

bool BlockTable::Load(const json::Value& document, BlockTable* out,
                      std::string* error) {
  if (out == nullptr) {
    if (error != nullptr) {
      *error = "null_output";
    }
    return false;
  }
  if (!document.IsObject()) {
    if (error != nullptr) {
      *error = "invalid_block_document";
    }
    return false;
  }
  BlockTable table;
  const json::Value* enabled = document.Find("enabled");
  table.enabled_ = enabled == nullptr || enabled->AsBool(true);
  const json::Value* list = document.Find("list");
  if (list != nullptr && list->IsArray()) {
    for (const json::Value& item : list->array) {
      if (!item.IsObject()) {
        continue;
      }
      BlockRule rule;
      const json::Value* url = item.Find("url");
      const json::Value* type = item.Find("type");
      const json::Value* rule_enabled = item.Find("enabled");
      rule.url = url != nullptr ? url->AsString("") : "";
      rule.enabled =
          rule_enabled == nullptr || rule_enabled->AsBool(true);
      rule.target = type != nullptr && type->AsString("") == "blockResponse"
                        ? BlockTarget::kResponse
                        : BlockTarget::kRequest;
      table.rules_.push_back(rule);
    }
  }
  *out = std::move(table);
  return true;
}

void BlockTable::Add(BlockRule rule) { rules_.push_back(std::move(rule)); }

bool BlockTable::Blocks(const std::string& url, BlockTarget target) const {
  if (!enabled_ || url.empty()) {
    return false;
  }
  for (const BlockRule& rule : rules_) {
    if (!rule.enabled || rule.target != target) {
      continue;
    }
    if (common::MatchHostWildcard(rule.url, url).matched) {
      return true;
    }
  }
  return false;
}

BlockInterceptor::BlockInterceptor(BlockTable table) : table_(std::move(table)) {}

bool BlockInterceptor::Run(Hook hook, Exchange* exchange, std::string* error) {
  (void)error;
  if (exchange == nullptr) {
    return false;
  }
  if (hook == Hook::kOnRequest &&
      table_.Blocks(exchange->url, BlockTarget::kRequest)) {
    exchange->blocked_request = true;
    return true;
  }
  if (hook == Hook::kOnResponse &&
      table_.Blocks(exchange->url, BlockTarget::kResponse)) {
    exchange->blocked_response = true;
    return true;
  }
  return false;
}

}  // namespace aquascope::interceptors