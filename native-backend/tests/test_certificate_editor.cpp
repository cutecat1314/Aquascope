#include <filesystem>
#include <iostream>
#include <stdexcept>
#include "runtime/native_backend.h"
#include "runtime/json_helpers.h"
#include "storage/atomic_file.h"

using namespace aquascope;
using json::Value;
using runtime::Parse;
using runtime::Text;
namespace {
void Check(bool condition, const char* message) { if (!condition) throw std::runtime_error(message); }
std::string Read(const std::string& path) {
  std::string data; Check(storage::ReadFileBytes(path, &data), "read fixture"); return data;
}
Value Call(runtime::NativeBackend& app, const std::string& action, const std::string& target = "") {
  auto q = Value::Object(); q.Set("feature", Value::String("certificates"));
  q.Set("action", Value::String(action)); q.Set("target", Value::String(target));
  q.Set("fields", Value::Array());
  const auto raw = app.Editor(json::Serialize(q));
  Check(raw.find("PRIVATE KEY") == std::string::npos, "certificate response must not expose key");
  return Parse(Text(Parse(raw),"output"));
}
std::string Hash(runtime::NativeBackend& app) { return Text(Call(app,"get"),"sha256"); }
void Reject(runtime::NativeBackend& app, const std::string& root, const std::string& action,
            const std::string& target) {
  const auto before = Hash(app), cert = Read(root+"/ca.crt"), key = Read(root+"/ca_key.pem");
  bool rejected = false;
  try { Call(app,action,target); } catch (const std::exception&) { rejected = true; }
  Check(rejected, "invalid export must fail");
  Check(before == Hash(app) && cert == Read(root+"/ca.crt") && key == Read(root+"/ca_key.pem"), "failed operation retains active material");
}
}
int main() {
  const auto root = (std::filesystem::temp_directory_path()/("aquascope-ca-editor-"+std::to_string(runtime::NowMs()))).string();
  std::string final_hash;
  try {
    {
      runtime::NativeBackend app(root);
      const auto first = Hash(app);
      Check(first.size()==64 && Call(app,"get").Find("valid")->AsBool(false), "bootstrap certificate metadata");
      Check(Text(Call(app,"get"),"trust")=="unverified" &&
                !Call(app,"get").Find("trustDetectable")->AsBool(true) &&
                Call(app,"get").Find("chainIncluded")->AsBool(false),
            "trust stays undetected and the chain is advertised");
      Check(Call(app,"get").Find("leafValidityHours")->AsInt(0)==24,
            "leaf validity is reported to the UI");
      Call(app,"export_ca",root+"/exports/ca.crt");
      Check(Read(root+"/exports/ca.crt")==Read(root+"/ca.crt"), "public CRT exact export");
      Reject(app,root,"export_ca",root+"/outside.pem");
      Call(app,"generate_ca");
      Check(Hash(app)!=first, "generation activates fresh CA");
      Check(Call(app,"get").Find("canRestore")->AsBool(false), "rotation creates checkpoint");
      Call(app,"restore_ca"); Check(Hash(app)==first, "restore previous CA");
      final_hash=Hash(app);
    }
    { runtime::NativeBackend reopened(root); Check(Hash(reopened)==final_hash, "restart preserves certificate"); }
    std::filesystem::remove_all(root);
    std::cout << "Certificate generation, restore, export, rejection and restart passed\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n'; std::filesystem::remove_all(root); return 1;
  }
}
