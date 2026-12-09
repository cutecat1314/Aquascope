#include "app_services.h"
#include "json_value.h"

#include <chrono>
#include <cstdio>
#include <filesystem>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string TempRoot() {
  const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_ui_services_" + std::to_string(stamp)))
          .string();
  std::filesystem::create_directories(root);
  return root;
}

void TestServices() {
  const std::string root = TempRoot();
  aquascope::capture::BodyStore bodies(root + "/bodies", 1024 * 1024);
  uint64_t request_body = 0;
  uint64_t response_body = 0;
  bodies.Create(1, 1, 0, &request_body);
  bodies.Append(request_body, reinterpret_cast<const uint8_t*>("request"), 7, true);
  bodies.Create(1, 2, 0, &response_body);
  bodies.Append(response_body,
                reinterpret_cast<const uint8_t*>("{\"ok\":true}"), 11, true);
  bodies.Flush(response_body);

  aquascope::query::CaptureIndex index(&bodies);
  aquascope::query::RecordSummary summary;
  summary.record_id = 1;
  summary.request_body_id = request_body;
  summary.response_body_id = response_body;
  summary.method = "GET";
  summary.url = "https://ui.test/";
  summary.status = 200;
  summary.request_bytes = 7;
  summary.response_bytes = 11;
  index.Add(summary);
  index.AppendFrame(1, "frame-1");

  aquascope::capture::HistoryCoordinator history(root, root + "/history");
  aquascope::capture::FavoriteStore favorites;
  aquascope::tools::ReplayManager replay;

  bool capture_value = false;
  std::string copied;
  std::string saved_name;
  std::string saved_content;
  bool config_value = true;
  std::string editor_input;
  int interaction_begins = 0;
  int interaction_ends = 0;

  aquascope::runtime::AppServicePorts ports;
  ports.set_capture = [&capture_value](bool value) {
    capture_value = value;
    return true;
  };
  ports.clear_capture = [] { return true; };
  ports.copy_text = [&copied](const std::string& text) {
    copied = text;
    return true;
  };
  ports.save_file = [&saved_name, &saved_content](const std::string& name,
                                                 const std::string& content) {
    saved_name = name;
    saved_content = content;
    return true;
  };
  ports.save_bytes = [&saved_name](const std::string& name,
                                   const std::string&) {
    saved_name = name;
    return true;
  };
  ports.snapshot = [] { return std::string("{\"running\":true}"); };
  ports.config = [&config_value] {
    return std::string("{\"enabled\":") + (config_value ? "true" : "false") + "}";
  };
  ports.set_config = [&config_value](const std::string&, bool enabled) {
    config_value = enabled;
    return std::string("{\"rules\":[{\"enabled\":false}],\"clearConfirm\":false}");
  };
  ports.editor = [&editor_input](const std::string& payload) {
    editor_input = payload;
    return std::string("{\"fields\":[]}");
  };
  ports.interaction_begin = [&interaction_begins] { ++interaction_begins; };
  ports.interaction_end = [&interaction_ends] { ++interaction_ends; };

  aquascope::runtime::AppServices services(&bodies, &index, &history, &favorites,
                                          &replay, ports);
  aquascope::runtime::BackendRouter router(
      [&services](const std::string& method, const std::string& payload) {
        return services.Handle(method, payload);
      });

  auto dispatch = [&router](const std::string& method, const std::string& payload) {
    aquascope::runtime::DispatchRequest request;
    request.method = method;
    request.payload = payload;
    return router.Dispatch(request, 1000);
  };

  auto result = dispatch("getSnapshot", "");
  Check(result.ok && result.output == "{\"running\":true}",
        "ui getSnapshot routes to native port");

  result = dispatch("setCapture", "true");
  Check(result.ok && capture_value, "ui setCapture applies");
  result = dispatch("setCapture", "bad");
  Check(!result.ok && result.error == "invalid_arguments",
        "ui setCapture rejects non-bool");

  result = dispatch("getDetail", "{\"id\":1}");
  Check(result.ok && result.output.find("https://ui.test/") != std::string::npos,
        "ui getDetail dto");
  Check(result.output.find("\"id\":\"1\"") != std::string::npos,
        "ui getDetail identity");

  result = dispatch("getBody",
                    "{\"id\":1,\"side\":\"response\",\"offset\":0,\"limit\":16}");
  Check(result.ok && result.output.find("\"text\":\"{\\\"ok\\\":true}\"") != std::string::npos,
        "ui getBody text page");
  if (!result.ok || result.output.find("\"total\":11") == std::string::npos) {
    std::fprintf(stderr, "getBody actual: %s error=%s",
                 result.output.c_str(), result.error.c_str());
    std::fputc(10, stderr);
  }
  Check(result.output.find("\"total\":11") != std::string::npos,
        "ui getBody total");

  result = dispatch("getFrames", "{\"id\":1,\"offset\":0,\"limit\":10}");
  Check(result.ok && result.output.find("\"items\"") != std::string::npos &&
            result.output.find("frame-1") != std::string::npos,
        "ui getFrames page");

  result = dispatch("getJsonDocument", "{\"id\":1,\"side\":\"response\"}");
  Check(result.ok && result.output == "{\"ok\":true}",
        "ui getJsonDocument returns original text");

  const std::string body_path = (std::filesystem::path(root) / "body.bin").generic_string();
  result = dispatch("exportBody",
                    "{\"id\":1,\"direction\":\"response\",\"targetPath\":\"" +
                        body_path + "\"}");
  Check(result.ok && result.output == "true", "ui exportBody writes");
  Check(std::filesystem::exists(body_path), "ui exportBody file exists");

  const std::string har_path = (std::filesystem::path(root) / "records.har").generic_string();
  result = dispatch("exportHar", "{\"targetPath\":\"" + har_path + "\"}");
  Check(result.ok && result.output == "true" && std::filesystem::exists(har_path),
        "ui exportHar writes");

  result = dispatch("copyText", "hello");
  Check(result.ok && copied == "hello", "ui copyText");
  result = dispatch("copyText", std::string(1024 * 1024 + 1, 'x'));
  Check(!result.ok && result.error == "copy_limit", "ui copyText limit");

  result = dispatch("runTool",
                    "{\"operation\":\"hash.md5\",\"input\":\"abc\"}");
  Check(result.ok &&
            result.output.find("900150983cd24fb0d6963f7d28e17f72") !=
                std::string::npos,
        "ui runTool routes");

  result = dispatch("structure", "{\"a\":1}");
  Check(result.ok && result.output == "{\"a\":1}", "ui structure normalizes");

  using aquascope::json::Value;
  auto tree_query = [](const std::string& document, const std::string& path,
                       const std::string& action, const std::string& item = "",
                       const std::string& value = "null", const std::string& key = "", int offset = 0) {
    auto q = Value::Object(), fields = Value::Array();
    q.Set("feature", Value::String("jsonTree")); q.Set("action", Value::String(action));
    q.Set("item", Value::String(item)); q.Set("offset", Value::Integer(offset));
    for (const auto& entry : std::vector<std::pair<std::string,std::string>>{
             {"document",document},{"path",path},{"value",value},{"key",key}}) {
      auto field = Value::Object(); field.Set("id",Value::String(entry.first));
      field.Set("value",Value::String(entry.second)); fields.Push(field);
    }
    q.Set("fields",fields); return aquascope::json::Serialize(q);
  };
  auto state = [&](const std::string& q) {
    auto r = dispatch("structure", q); Value out;
    Check(r.ok && aquascope::json::Parse(r.output,&out).ok, "real structure DTO succeeds");
    return out;
  };
  auto field = [](const Value& dto, const std::string& id) {
    const auto* fields = dto.Find("fields");
    if (fields) for (const auto& f : fields->array)
      if (f.Find("id")->AsString("") == id) return f.Find("value")->AsString("");
    return std::string();
  };
  const std::string original = "{\"items\":[1,2],\"a/b\":true,\"\":null}";
  auto dto = state(tree_query(original,"[]","get"));
  Check(dto.Find("feature") && dto.Find("feature")->AsString("") == "jsonTree" &&
        dto.Find("total")->AsInt(0) == 3 && dto.Find("connected") && dto.Find("actions"), "tree DTO matches ArkTS envelope");
  dto = state(tree_query(original,"[]","open","0"));
  Check(field(dto,"path") == "[\"items\"]", "tree opens object children by ordinal");
  dto = state(tree_query(original,"[\"items\"]","open","1"));
  Check(field(dto,"value") == "2", "tree opens array scalar");
  dto = state(tree_query(original,"[\"items\",1]","set","","42"));
  Check(field(dto,"document").find("[1,42]") != std::string::npos, "tree replaces nested value");
  dto = state(tree_query(field(dto,"document"),"[\"items\",1]","up"));
  Check(field(dto,"document").find("[42,1]") != std::string::npos && field(dto,"path") == "[\"items\",0]", "tree reorder preserves selection");
  dto = state(tree_query(original,"[\"items\"]","add","","7"));
  Check(field(dto,"document").find("[1,2,7]") != std::string::npos, "tree appends array element");
  dto = state(tree_query(original,"[\"items\",0]","delete"));
  Check(field(dto,"document").find("[2]") != std::string::npos && field(dto,"path") == "[\"items\"]", "tree delete selects parent");
  dto = state(tree_query(original,"[\"a/b\"]","rename","","null","q\""));
  Check(field(dto,"path") == "[\"q\\\"\"]", "tree rename retains escaped keys");
  dto = state(tree_query(original,"[]","open","2"));
  Check(field(dto,"path") == "[\"\"]" && field(dto,"value") == "null", "tree supports empty keys");
  auto array = Value::Array(); for (int n=0;n<120;n++) array.Push(Value::Integer(n));
  dto = state(tree_query(aquascope::json::Serialize(array),"[]","get","","null","",50));
  Check(dto.Find("items")->array.size() == 50 && dto.Find("offset")->AsInt(0) == 50 &&
        dto.Find("total")->AsInt(0) == 120, "tree pages large arrays");
  for (const auto& path : {"[\"absent\"]", "[\"items\",-1]", "[\"items\",1.5]"})
    Check(!dispatch("structure",tree_query(original,path,"get")).ok, "tree rejects invalid paths");
  Check(!dispatch("structure",tree_query(original,"[\"a/b\"]","rename","","null","items")).ok, "tree rejects duplicate key");
  Check(!dispatch("structure",tree_query(std::string(524289,' '),"[]","get")).ok, "tree enforces document limit");

  result = dispatch("editor", "{\"feature\":\"xml\",\"action\":\"format\"}");
  Check(result.ok && editor_input.find("xml") != std::string::npos,
        "ui editor routes");

  result = dispatch("saveNativeImage", "png-bytes");
  Check(result.ok && saved_name == "qrcode.png", "ui saveNativeImage");
  Check(interaction_begins == 3 && interaction_ends == 3,
        "ui system interaction pause bounds exports");

  result = dispatch("getConfig", "");
  Check(result.ok && result.output.find("true") != std::string::npos,
        "ui getConfig");
  result = dispatch("setConfig", "{\"id\":\"capture\",\"enabled\":false}");
  Check(result.ok && !config_value &&
            result.output.find("\"rules\"") != std::string::npos,
        "ui setConfig returns updated config");
  result = dispatch("setConfig", "{\"id\":\"capture\"}");
  Check(!result.ok && result.error == "invalid_config_arguments",
        "ui setConfig validates");

  result = dispatch("copyUrl", "1");
  Check(result.ok && copied == "https://ui.test/", "ui copyUrl");

  result = dispatch("releaseDetail", "1");
  Check(result.ok, "ui releaseDetail");
  result = dispatch("releaseLibrary", "");
  Check(result.ok, "ui releaseLibrary");

  result = dispatch("clear", "");
  Check(result.ok && index.Total() == 0, "ui clear resets index");
  result = dispatch("getDetail", "{\"id\":1}");
  Check(!result.ok && result.error == "request_expired",
        "ui detail after clear expired");

  result = dispatch("openFeature", "toolbox");
  Check(result.ok && result.navigation, "ui navigation routed without handler");
  result = dispatch("unknownMethod", "");
  Check(!result.ok && result.error == "unknown_method",
        "ui unknown method rejected");

  std::error_code code;
  std::filesystem::remove_all(root, code);
}

}  // namespace

int main() {
  TestServices();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d ui service check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("UI service checks passed\n");
  return 0;
}
