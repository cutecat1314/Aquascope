// Host harness for the production capture backend.
//
// It starts the same `runtime::NativeBackend` the N-API layer drives on the
// device and exposes its method dispatch over stdin/stdout, so host
// integration tests can exercise the production capture, index and body
// pipeline without a device. The ArkTS VPN tunnel can point at this listener
// exactly like it points at the on-device proxy.
#include <filesystem>
#include <iostream>
#include <string>

#include "runtime/json_helpers.h"
#include "runtime/native_backend.h"
#include "storage/atomic_file.h"
#include "tls/cert_authority.h"

using namespace aquascope;

int main(int argc, char** argv) {
  std::string root;
  for (int i = 1; i < argc; ++i) {
    if (std::string(argv[i]) == "--root" && i + 1 < argc) root = argv[++i];
  }
  if (root.empty()) {
    std::cerr << "usage: proxy_host --root <storage directory>\n";
    return 2;
  }
  std::error_code code;
  std::filesystem::create_directories(root + "/.aquascope", code);

  // A dedicated authority keeps the harness independent from any host state.
  tls::CertificateAuthority authority;
  const std::string ca_certificate = root + "/ca.crt";
  const std::string ca_key = root + "/ca_key.pem";
  const std::string origin_certificate = root + "/origin.crt";
  const std::string origin_key = root + "/origin.key";
  std::string error;
  if (!authority.GenerateToFiles(ca_certificate, ca_key, &error)) {
    std::cerr << "authority generation failed: " << error << '\n';
    return 1;
  }
  tls::CertificateMaterial origin_material;
  if (authority.Issue("127.0.0.1", true, &origin_material, &error) !=
      tls::TlsStatus::kOk) {
    std::cerr << "origin certificate issuance failed: " << error << '\n';
    return 1;
  }
  if (!storage::AtomicWriteFile(origin_certificate, origin_material.cert_pem,
                                false)
           .ok() ||
      !storage::AtomicWriteFile(origin_key, origin_material.key_pem, false)
           .ok()) {
    std::cerr << "origin certificate write failed\n";
    return 1;
  }
  std::string pem;
  if (!storage::ReadFileBytes(ca_certificate, &pem)) {
    std::cerr << "authority certificate unreadable\n";
    return 1;
  }
  json::Value preferences = json::Value::Object();
  preferences.Set("nativeUpstreamCaPem", json::Value::String(pem));
  storage::AtomicWriteFile(root + "/ui_config.json", json::Serialize(preferences),
                           false);
  storage::AtomicWriteFile(root + "/.aquascope/config.cnf",
                           "{\"port\":0,\"enableSsl\":true,"
                           "\"enabledHttp2\":true}",
                           false);

  runtime::NativeBackend app(root);
  if (!app.SetCapture(true)) {
    std::cerr << "capture start failed\n";
    return 1;
  }

  json::Value hello = json::Value::Object();
  hello.Set("proxy", json::Value::Integer(app.port()));
  hello.Set("ca", json::Value::String(ca_certificate));
  hello.Set("originCert", json::Value::String(origin_certificate));
  hello.Set("originKey", json::Value::String(origin_key));
  std::cout << json::Serialize(hello) << std::endl;

  std::string line;
  while (std::getline(std::cin, line)) {
    // Windows clients send CRLF; trim before the request is parsed.
    while (!line.empty() && (line.back() == '\r' || line.back() == '\n' ||
                             line.back() == ' ' || line.back() == '\t'))
      line.pop_back();
    if (line.empty()) continue;
    if (line == "quit") break;
    json::Value request;
    if (!json::Parse(line, &request).ok) {
      std::cout << "{\"ok\":false,\"output\":\"\",\"error\":\"invalid_json\"}"
                << std::endl;
      continue;
    }
    auto result = app.Handle(runtime::Text(request, "method"),
                             runtime::Text(request, "payload"));
    json::Value response = json::Value::Object();
    response.Set("ok", json::Value::Bool(result.ok));
    response.Set("output", json::Value::String(result.output));
    response.Set("error", json::Value::String(result.error));
    std::cout << json::Serialize(response) << std::endl;
  }
  app.Stop();
  return 0;
}
