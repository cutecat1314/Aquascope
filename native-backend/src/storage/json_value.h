#ifndef AQUASCOPE_STORAGE_JSON_VALUE_H
#define AQUASCOPE_STORAGE_JSON_VALUE_H

#include <cstddef>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace aquascope::json {

enum class Type { kNull, kBool, kNumber, kString, kArray, kObject };

struct Value {
  Type type = Type::kNull;
  bool bool_value = false;
  std::string number_text;
  std::string string_value;
  std::vector<Value> array;
  std::vector<std::pair<std::string, Value>> object;

  static Value Null();
  static Value Bool(bool value);
  static Value String(std::string value);
  static Value Number(std::string text);
  static Value Integer(int64_t value);
  static Value Array();
  static Value Object();

  bool IsNull() const { return type == Type::kNull; }
  bool IsObject() const { return type == Type::kObject; }
  bool IsArray() const { return type == Type::kArray; }
  bool IsString() const { return type == Type::kString; }
  bool IsBool() const { return type == Type::kBool; }
  bool IsNumber() const { return type == Type::kNumber; }

  const Value* Find(const std::string& key) const;
  Value* Find(const std::string& key);
  void Set(const std::string& key, Value value);
  void Push(Value value);

  bool AsBool(bool fallback) const;
  int64_t AsInt(int64_t fallback) const;
  double AsDouble(double fallback) const;
  std::string AsString(const std::string& fallback) const;
  bool AsStringArray(std::vector<std::string>* out) const;
};

struct ParseResult {
  bool ok = false;
  std::size_t offset = 0;
  std::string error;
};

ParseResult Parse(const std::string& input, Value* out);

std::string Serialize(const Value& value);

}  // namespace aquascope::json

#endif