// Settings editors persist one document. These checks pin the save path to the
// settings document only: unchanged saves do no I/O, configuration changes do
// not re-commit rule documents, and rule versions stay untouched.
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <stdexcept>

#include "runtime/json_helpers.h"
#include "runtime/native_backend.h"
#include "storage/atomic_file.h"

using namespace aquascope;
using json::Value;
using runtime::Parse;
using runtime::Text;

namespace {
void Check(bool condition, const char* message) {
  if (!condition) throw std::runtime_error(message);
}
Value Query(const std::string& feature, const std::string& action,
            const std::string& document = "") {
  auto query = Value::Object();
  query.Set("feature", Value::String(feature));
  query.Set("action", Value::String(action));
  query.Set("token", Value::String(""));
  auto fields = Value::Array();
  if (!document.empty()) {
    auto field = Value::Object();
    field.Set("id", Value::String("document"));
    field.Set("value", Value::String(document));
    field.Set("kind", Value::String("json"));
    fields.Push(field);
  }
  query.Set("fields", fields);
  return query;
}
Value Execute(runtime::NativeBackend& app, const std::string& feature,
              const std::string& action, const std::string& document = "") {
  return Parse(app.Editor(json::Serialize(Query(feature, action, document))));
}
std::string Document(runtime::NativeBackend& app, const std::string& feature) {
  const auto state = Execute(app, feature, "get");
  const auto* fields = state.Find("fields");
  Check(fields != nullptr && fields->IsArray() && fields->array.size() == 1,
        "settings editor exposes one document field");
  const std::string document = Text(fields->array[0], "value");
  Check(!document.empty(), "settings document is present");
  return document;
}
std::string Save(runtime::NativeBackend& app, const std::string& feature,
                 const std::string& document) {
  const auto state = Execute(app, feature, "save", document);
  const auto* fields = state.Find("fields");
  Check(fields != nullptr && fields->IsArray() && fields->array.size() == 1,
        "saved settings return the document field");
  return Text(fields->array[0], "value");
}
/** Seed one real rule so a settings save has rule documents it must not touch. */
void SaveBlockRule(runtime::NativeBackend& app) {
  auto query = Value::Object();
  query.Set("feature", Value::String("block"));
  query.Set("action", Value::String("save"));
  query.Set("token", Value::String(""));
  auto field = Value::Object();
  field.Set("id", Value::String("rule"));
  field.Set("value", Value::String(R"({"url":"*.settings.invalid/*","enabled":true})"));
  field.Set("kind", Value::String("json"));
  auto fields = Value::Array();
  fields.Push(field);
  query.Set("fields", fields);
  const auto state = Parse(app.Editor(json::Serialize(query)));
  Check(state.Find("items") != nullptr, "block rule save returns the rule list");
}
std::string WithPort(const std::string& document, int64_t port) {
  auto value = Parse(document);
  Check(value.IsObject(), "settings document is an object");
  value.Set("port", Value::Integer(port));
  return json::Serialize(value);
}
std::string WithTheme(const std::string& document, const std::string& theme) {
  auto value = Parse(document);
  Check(value.IsObject(), "preferences document is an object");
  value.Set("theme", Value::String(theme));
  return json::Serialize(value);
}
// Rule files and the applied-version receipt are the observable side effects a
// redundant settings save used to produce.
std::map<std::string, std::pair<uintmax_t, std::filesystem::file_time_type>>
RuleFiles(const std::string& root) {
  std::map<std::string, std::pair<uintmax_t, std::filesystem::file_time_type>>
      files;
  for (const auto& entry : std::filesystem::directory_iterator(root)) {
    if (!entry.is_regular_file()) continue;
    const auto name = entry.path().filename().string();
    if (name.rfind("request_", 0) != 0 && name != ".native-state.json") continue;
    files[name] = {entry.file_size(), entry.last_write_time()};
  }
  return files;
}
void CheckRuleFilesUntouched(
    const std::string& root,
    const std::map<std::string, std::pair<uintmax_t, std::filesystem::file_time_type>>&
        before,
    const char* message) {
  Check(RuleFiles(root) == before, message);
}
}  // namespace

int main() {
  const auto root =
      (std::filesystem::temp_directory_path() /
       ("aquascope-settings-editor-" + std::to_string(runtime::NowMs())))
          .string();
  const auto config_path = root + "/.aquascope/config.cnf";
  const auto preferences_path = root + "/ui_config.json";
  try {
    {
      runtime::NativeBackend app(root);
      SaveBlockRule(app);
      const std::string document = Document(app, "settings");
      const uint64_t version = app.applied_version();
      const bool config_existed = std::filesystem::exists(config_path);
      const auto config_time = config_existed
                                   ? std::filesystem::last_write_time(config_path)
                                   : std::filesystem::file_time_type::min();
      const auto rules = RuleFiles(root);

      Save(app, "settings", document);
      Check(app.applied_version() == version,
            "unchanged settings save keeps the applied rule version");
      Check(std::filesystem::exists(config_path) == config_existed,
            "unchanged settings save does not publish a configuration file");
      if (config_existed)
        Check(std::filesystem::last_write_time(config_path) == config_time,
              "unchanged settings save leaves the configuration file intact");
      CheckRuleFilesUntouched(root, rules,
                              "unchanged settings save leaves rule files intact");

      const std::string changed = WithPort(document, 9199);
      const std::string saved = Save(app, "settings", changed);
      Check(Parse(saved).Find("port") != nullptr &&
                runtime::Number(Parse(saved), "port") == 9199,
            "settings save normalizes the edited port");
      Check(app.applied_version() == version,
            "configuration save does not bump the rule version");
      CheckRuleFilesUntouched(root, rules,
                              "configuration save does not rewrite rule documents");
      std::string published;
      Check(storage::ReadFileBytes(config_path, &published) &&
                published.find("\"port\":9199") != std::string::npos,
            "configuration save publishes the port atomically");

      // Re-saving the normalized document is a no-op again.
      const auto published_time = std::filesystem::last_write_time(config_path);
      Save(app, "settings", saved);
      Check(std::filesystem::last_write_time(config_path) == published_time,
            "repeated configuration save skips the identical file");
      Check(app.applied_version() == version,
            "repeated configuration save keeps the rule version");

      bool rejected = false;
      try {
        Save(app, "settings", "[]");
      } catch (const std::exception&) {
        rejected = true;
      }
      Check(rejected, "non-object settings document is rejected");
      std::string after;
      Check(storage::ReadFileBytes(config_path, &after) && after == published,
            "rejected settings save leaves the published configuration intact");

      const std::string preferences = Document(app, "preferences");
      Check(!std::filesystem::exists(preferences_path),
            "preferences file is created by its first real save");
      const std::string themed = Save(app, "preferences",
                                      WithTheme(preferences, "dark"));
      Check(Parse(themed).Find("theme") != nullptr &&
                Text(Parse(themed), "theme") == "dark",
            "preferences save applies the theme");
      const auto preferences_time =
          std::filesystem::last_write_time(preferences_path);
      Save(app, "preferences", themed);
      Check(std::filesystem::last_write_time(preferences_path) ==
                preferences_time,
            "unchanged preferences save skips the identical file");
      Check(app.applied_version() == version,
            "preferences save never bumps the rule version");
    }
    {
      runtime::NativeBackend reopened(root);
      Check(runtime::Number(Parse(Document(reopened, "settings")), "port") ==
                9199,
            "configuration survives a restart");
      Check(Text(Parse(Document(reopened, "preferences")), "theme") == "dark",
            "preferences survive a restart");
    }
    std::filesystem::remove_all(root);
    std::cout << "Settings save scope, no-op skip and restart persistence passed\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    std::filesystem::remove_all(root);
    return 1;
  }
}
