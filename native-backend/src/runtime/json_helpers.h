#ifndef AQUASCOPE_RUNTIME_JSON_HELPERS_H
#define AQUASCOPE_RUNTIME_JSON_HELPERS_H
#include <chrono>
#include <cstdio>
#include <ctime>
#include <map>
#include <stdexcept>
#include <string>

#include "../storage/json_value.h"
namespace aquascope::runtime {
inline std::string Text(const json::Value& v, const std::string& key,
                        const std::string& fallback = "") {
  const auto* p = v.Find(key);
  return p ? p->AsString(fallback) : fallback;
}
inline int64_t Number(const json::Value& v, const std::string& key,
                      int64_t fallback = 0) {
  const auto* p = v.Find(key);
  return p ? p->AsInt(fallback) : fallback;
}
inline bool Boolean(const json::Value& v, const std::string& key,
                    bool fallback = false) {
  const auto* p = v.Find(key);
  return p ? p->AsBool(fallback) : fallback;
}
inline json::Value Parse(const std::string& text) {
  json::Value out;
  if (!json::Parse(text, &out).ok) throw std::runtime_error("invalid_json");
  return out;
}
inline const std::vector<json::Value>& Items(const json::Value& v) {
  const auto* p = v.Find("list");
  if (!p) p = v.Find("rules");
  static const std::vector<json::Value> empty;
  return p && p->IsArray() ? p->array : empty;
}
inline int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}
inline std::string IsoFromMs(int64_t milliseconds) {
  const std::time_t seconds = static_cast<std::time_t>(milliseconds / 1000);
  std::tm utc{};
#ifdef _WIN32
  gmtime_s(&utc, &seconds);
#else
  gmtime_r(&seconds, &utc);
#endif
  const int fraction = static_cast<int>(milliseconds % 1000);
  char buffer[40];
  std::snprintf(buffer, sizeof(buffer), "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday, utc.tm_hour,
                utc.tm_min, utc.tm_sec, fraction < 0 ? fraction + 1000 : fraction);
  return buffer;
}
inline json::Value Fields(const json::Value& query) {
  json::Value fields = json::Value::Object();
  const auto* p = query.Find("fields");
  if (p && p->IsArray())
    for (const auto& f : p->array)
      fields.Set(Text(f, "id"), json::Value::String(Text(f, "value")));
  return fields;
}
}  // namespace aquascope::runtime
#endif
