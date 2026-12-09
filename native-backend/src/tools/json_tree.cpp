#include "json_tree.h"

#include <algorithm>
#include <stdexcept>
#include <string>

namespace aquascope::tools {
namespace {
using json::Value;
constexpr std::size_t kDocumentLimit = 512 * 1024;
std::string Text(const Value& node, const std::string& key,
                 const std::string& fallback = "") {
  auto* value = node.Find(key);
  return value ? value->AsString(fallback) : fallback;
}
Value Parse(const std::string& text) {
  Value value;
  if (!json::Parse(text, &value).ok) throw std::runtime_error("invalid_json");
  return value;
}
std::size_t Index(const std::string& text) {
  if (text.empty() || text.size() > 16 ||
      text.find_first_not_of("0123456789") != std::string::npos)
    throw std::runtime_error("invalid_json_path");
  try { return static_cast<std::size_t>(std::stoull(text)); }
  catch (...) { throw std::runtime_error("invalid_json_path"); }
}
std::size_t ArrayIndex(const Value& value) {
  if (!value.IsNumber()) throw std::runtime_error("invalid_json_path");
  return Index(value.number_text);
}
Value* Resolve(Value& root, const Value& path) {
  Value* node = &root;
  for (const auto& part : path.array) {
    if (node->IsObject() && part.IsString()) {
      node = node->Find(part.string_value);
      if (!node) throw std::runtime_error("invalid_json_path");
    } else if (node->IsArray()) {
      const auto index = ArrayIndex(part);
      if (index >= node->array.size()) throw std::runtime_error("invalid_json_path");
      node = &node->array[index];
    } else throw std::runtime_error("invalid_json_path");
  }
  return node;
}
std::string Preview(const std::string& value, std::size_t limit) {
  if (value.size() <= limit) return value;
  while (limit && (static_cast<unsigned char>(value[limit]) & 0xC0) == 0x80) --limit;
  return value.substr(0, limit) + "…";
}
void Field(Value& fields, const std::string& id, const std::string& value,
           const std::string& kind = "text") {
  auto field = Value::Object();
  field.Set("id", Value::String(id));
  field.Set("label", Value::String(id));
  field.Set("value", Value::String(value));
  field.Set("kind", Value::String(kind));
  field.Set("choices", Value::Array());
  field.Set("choiceLabels", Value::Array());
  fields.Push(std::move(field));
}
}  // namespace

Value BuildJsonTree(const Value& query) {
  Value fields = Value::Object();
  const auto* supplied = query.Find("fields");
  if (!supplied || !supplied->IsArray() || supplied->array.size() > 64)
    throw std::runtime_error("invalid_structure_arguments");
  for (const auto& field : supplied->array) {
    const auto id = Text(field, "id");
    if (fields.Find(id)) throw std::runtime_error("duplicate_json_field");
    fields.Set(id, Value::String(Text(field, "value")));
  }
  const auto source = Text(fields, "document", "{}");
  if (source.size() > kDocumentLimit) throw std::runtime_error("json_document_limit");
  auto document = Parse(source);
  auto path = Parse(Text(fields, "path", "[]"));
  if (!path.IsArray() || path.array.size() > 64)
    throw std::runtime_error("invalid_json_path");
  auto* node = Resolve(document, path);
  const auto action = Text(query, "action", "get");
  std::string key = Text(fields, "key");
  if (action == "parent") {
    if (!path.array.empty()) path.array.pop_back();
  } else if (action == "open") {
    const auto index = Index(Text(query, "item"));
    if (path.array.size() >= 64) throw std::runtime_error("invalid_json_path");
    if (node->IsObject() && index < node->object.size())
      path.Push(Value::String(node->object[index].first));
    else if (node->IsArray() && index < node->array.size())
      path.Push(Value::Integer(static_cast<int64_t>(index)));
    else throw std::runtime_error("invalid_json_path");
  } else if (action == "set") {
    *node = Parse(Text(fields, "value", "null"));
  } else if (action == "add") {
    auto added = Parse(Text(fields, "value", "null"));
    if (node->IsObject()) {
      if (node->Find(key)) throw std::runtime_error("json_key_exists");
      node->Set(key, std::move(added));
    } else if (node->IsArray()) {
      const auto index = key.empty() ? node->array.size() : Index(key);
      if (index > node->array.size()) throw std::runtime_error("invalid_json_path");
      node->array.insert(node->array.begin() + index, std::move(added));
    } else throw std::runtime_error("json_container_required");
  } else if (action == "delete" || action == "rename" || action == "up" || action == "down") {
    if (path.array.empty()) throw std::runtime_error("json_root_edit");
    const auto part = path.array.back();
    path.array.pop_back();
    auto* parent = Resolve(document, path);
    if (parent->IsObject() && part.IsString()) {
      auto found = std::find_if(parent->object.begin(), parent->object.end(),
          [&](const auto& pair) { return pair.first == part.string_value; });
      if (action == "delete") parent->object.erase(found);
      else if (action == "rename") {
        if (key != part.string_value && parent->Find(key)) throw std::runtime_error("json_key_exists");
        found->first = key;
        path.Push(Value::String(key));
      } else throw std::runtime_error("json_array_required");
    } else if (parent->IsArray()) {
      const auto index = ArrayIndex(part);
      if (action == "delete") parent->array.erase(parent->array.begin() + index);
      else if (action == "up" || action == "down") {
        if ((action == "up" && index == 0) || (action == "down" && index + 1 >= parent->array.size()))
          throw std::runtime_error("invalid_json_path");
        const auto next = action == "up" ? index - 1 : index + 1;
        std::swap(parent->array[index], parent->array[next]);
        path.Push(Value::Integer(static_cast<int64_t>(next)));
      } else throw std::runtime_error("json_object_required");
    } else throw std::runtime_error("invalid_json_path");
  } else if (action != "get") throw std::runtime_error("unknown_structure_action");
  node = Resolve(document, path);
  const auto serialized = json::Serialize(document);
  if (serialized.size() > kDocumentLimit) throw std::runtime_error("json_document_limit");
  const auto total = node->IsArray() ? node->array.size() : node->IsObject() ? node->object.size() : 0;
  int64_t requested = 0;
  if (const auto* offset = query.Find("offset")) {
    if (!offset->IsNumber() || offset->number_text.find_first_not_of("0123456789") != std::string::npos)
      throw std::runtime_error("invalid_json_page");
    requested = offset->AsInt(-1);
    if (requested < 0) throw std::runtime_error("invalid_json_page");
  }
  std::size_t offset = action == "get" ? static_cast<std::size_t>(requested) : 0;
  if (offset >= total) offset = total ? (total - 1) / 50 * 50 : 0;
  auto items = Value::Array();
  for (std::size_t i = offset; i < std::min(total, offset + 50); ++i) {
    auto item = Value::Object();
    item.Set("id", Value::String(std::to_string(i)));
    item.Set("title", Value::String(node->IsArray() ? std::to_string(i) : Preview(node->object[i].first, 4096)));
    item.Set("detail", Value::String(Preview(json::Serialize(node->IsArray() ? node->array[i] : node->object[i].second), 256)));
    item.Set("enabled", Value::Bool(true));
    items.Push(std::move(item));
  }
  auto result = Value::Object();
  result.Set("version", Value::Integer(1));
  result.Set("feature", Value::String("jsonTree"));
  auto result_fields = Value::Array();
  Field(result_fields, "document", serialized, "json");
  Field(result_fields, "path", json::Serialize(path));
  Field(result_fields, "key", path.array.empty() ? "" : path.array.back().IsString() ? path.array.back().string_value : path.array.back().number_text);
  Field(result_fields, "value", json::Serialize(*node), "json");
  result.Set("fields", std::move(result_fields));
  auto actions = Value::Array();
  actions.Push(Value::String("set"));
  if (node->IsObject() || node->IsArray()) actions.Push(Value::String("add"));
  if (!path.array.empty()) {
    actions.Push(Value::String("delete"));
    auto parent_path = path;
    const auto part = parent_path.array.back(); parent_path.array.pop_back();
    auto* parent = Resolve(document, parent_path);
    if (parent->IsObject()) actions.Push(Value::String("rename"));
    else {
      auto index = ArrayIndex(part);
      if (index) actions.Push(Value::String("up"));
      if (index + 1 < parent->array.size()) actions.Push(Value::String("down"));
    }
  }
  result.Set("actions", std::move(actions));
  result.Set("items", std::move(items));
  result.Set("output", Value::String(""));
  result.Set("token", Value::String(""));
  result.Set("selected", Value::Integer(-1));
  result.Set("offset", Value::Integer(static_cast<int64_t>(offset)));
  result.Set("total", Value::Integer(static_cast<int64_t>(total)));
  result.Set("connected", Value::Bool(false));
  return result;
}
}  // namespace aquascope::tools
