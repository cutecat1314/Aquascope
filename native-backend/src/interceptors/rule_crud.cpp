#include "rule_crud.h"

#include "../common/match.h"

namespace aquascope::interceptors {
namespace {

const json::Value* Items(const json::Value& document, const std::string& key) {
  const json::Value* items = document.Find(key);
  return items != nullptr && items->IsArray() ? items : nullptr;
}

}  // namespace

RuleCrud::RuleCrud(json::Value document, std::string items_key,
                   std::vector<std::string> required_fields, Writer writer)
    : document_(std::move(document)),
      items_key_(std::move(items_key)),
      required_(std::move(required_fields)),
      writer_(std::move(writer)) {}

bool RuleCrud::ValidateItem(const json::Value& item, std::string* error) const {
  if (!item.IsObject()) {
    *error = "invalid_item";
    return false;
  }
  for (const std::string& field : required_) {
    const json::Value* value = item.Find(field);
    if (value == nullptr || !value->IsString() || value->string_value.empty()) {
      *error = "missing_field:" + field;
      return false;
    }
  }
  for (const char* field : {"url", "urlPattern", "match"}) {
    const json::Value* value = item.Find(field);
    if (value != nullptr && value->IsString()) {
      std::string pattern_error;
      if (!common::ValidatePattern(value->string_value, &pattern_error)) {
        *error = std::string("invalid_pattern:") + field + ":" + pattern_error;
        return false;
      }
    }
  }
  return true;
}

CrudResult RuleCrud::Commit(const json::Value& candidate) {
  CrudResult result;
  if (writer_ && !writer_(candidate)) {
    result.error = "config_write_failed";
    return result;
  }
  document_ = candidate;
  result.ok = true;
  return result;
}

std::size_t RuleCrud::Size() const {
  const json::Value* items = Items(document_, items_key_);
  return items != nullptr ? items->array.size() : 0;
}

CrudResult RuleCrud::Create(json::Value item) {
  std::string error;
  if (!ValidateItem(item, &error)) {
    CrudResult result;
    result.error = error;
    return result;
  }
  json::Value candidate = document_;
  json::Value* items = candidate.Find(items_key_);
  if (items == nullptr || !items->IsArray()) {
    items = &candidate.object.emplace_back(items_key_, json::Value::Array())
                 .second;
  }
  items->Push(std::move(item));
  CrudResult result = Commit(candidate);
  if (result.ok) {
    result.applied = 1;
  }
  return result;
}

CrudResult RuleCrud::Update(std::size_t index, json::Value item) {
  std::string error;
  if (!ValidateItem(item, &error)) {
    CrudResult result;
    result.error = error;
    return result;
  }
  json::Value candidate = document_;
  json::Value* items = candidate.Find(items_key_);
  if (items == nullptr || !items->IsArray() || index >= items->array.size()) {
    CrudResult result;
    result.error = "index_out_of_range";
    return result;
  }
  items->array[index] = std::move(item);
  CrudResult result = Commit(candidate);
  if (result.ok) {
    result.applied = 1;
  }
  return result;
}

CrudResult RuleCrud::Delete(std::size_t index) {
  json::Value candidate = document_;
  json::Value* items = candidate.Find(items_key_);
  if (items == nullptr || !items->IsArray() || index >= items->array.size()) {
    CrudResult result;
    result.error = "index_out_of_range";
    return result;
  }
  items->array.erase(items->array.begin() + static_cast<std::ptrdiff_t>(index));
  CrudResult result = Commit(candidate);
  if (result.ok) {
    result.applied = 1;
  }
  return result;
}

CrudResult RuleCrud::SetEnabled(std::size_t index, bool enabled) {
  json::Value candidate = document_;
  json::Value* items = candidate.Find(items_key_);
  if (items == nullptr || !items->IsArray() || index >= items->array.size()) {
    CrudResult result;
    result.error = "index_out_of_range";
    return result;
  }
  items->array[index].Set("enabled", json::Value::Bool(enabled));
  CrudResult result = Commit(candidate);
  if (result.ok) {
    result.applied = 1;
  }
  return result;
}

CrudResult RuleCrud::Move(std::size_t from, std::size_t to) {
  json::Value candidate = document_;
  json::Value* items = candidate.Find(items_key_);
  if (items == nullptr || !items->IsArray() || from >= items->array.size() ||
      to >= items->array.size()) {
    CrudResult result;
    result.error = "index_out_of_range";
    return result;
  }
  if (from != to) {
    json::Value moved = std::move(items->array[from]);
    items->array.erase(items->array.begin() + static_cast<std::ptrdiff_t>(from));
    items->array.insert(items->array.begin() + static_cast<std::ptrdiff_t>(to),
                        std::move(moved));
  }
  CrudResult result = Commit(candidate);
  if (result.ok) {
    result.applied = 1;
  }
  return result;
}

CrudResult RuleCrud::Import(const json::Value& imported) {
  json::Value list = json::Value::Array();
  if (imported.IsArray()) {
    list = imported;
  } else if (imported.IsObject()) {
    const json::Value* items = imported.Find(items_key_);
    if (items != nullptr && items->IsArray()) {
      list = *items;
    }
  }
  if (!list.IsArray()) {
    CrudResult result;
    result.error = "invalid_import";
    return result;
  }
  CrudResult result;
  json::Value candidate = document_;
  json::Value* items = candidate.Find(items_key_);
  if (items == nullptr || !items->IsArray()) {
    items = &candidate.object.emplace_back(items_key_, json::Value::Array())
                 .second;
  }
  std::size_t index = 0;
  for (const json::Value& item : list.array) {
    std::string error;
    if (ValidateItem(item, &error)) {
      items->Push(item);
      ++result.applied;
    } else {
      result.issues.push_back({index, "invalid_item", error});
    }
    ++index;
  }
  if (result.applied == 0) {
    result.ok = true;
    return result;
  }
  CrudResult commit = Commit(candidate);
  if (!commit.ok) {
    return commit;
  }
  result.ok = true;
  return result;
}

std::string RuleCrud::Export() const { return json::Serialize(document_); }

}  // namespace aquascope::interceptors