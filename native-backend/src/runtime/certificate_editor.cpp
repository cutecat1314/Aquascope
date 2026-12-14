#include "native_backend.h"
#include "json_helpers.h"
#include "../storage/atomic_file.h"

#include <filesystem>
#include <stdexcept>

namespace aquascope::runtime {
namespace {
using json::Value;

std::string ManagedPath(const std::string& path, const std::string& base) {
  std::error_code error;
  auto folder = std::filesystem::weakly_canonical(base, error);
  if (error || path.empty()) throw std::runtime_error("certificate_file_path_invalid");
  auto resolved = std::filesystem::weakly_canonical(path, error);
  if (error) throw std::runtime_error("certificate_file_path_invalid");
  auto relative = resolved.lexically_relative(folder);
  if (relative.empty() || relative.is_absolute()) throw std::runtime_error("certificate_file_path_invalid");
  for (const auto& part : relative)
    if (part == ".." || part == ".") throw std::runtime_error("certificate_file_path_invalid");
  return resolved.string();
}

void Validate(const tls::CertificateMaterial& material) {
  tls::CertificateAuthority candidate;
  std::string error;
  if (!candidate.Load(material.cert_pem, material.key_pem, &error)) throw std::runtime_error(error);
  const auto info = candidate.Info();
  if (!info.is_ca) throw std::runtime_error("ca_certificate_required");
  if (!info.valid_now) throw std::runtime_error("ca_certificate_expired_or_not_yet_valid");
}

Value State(const tls::CertificateAuthority& authority, bool can_restore) {
  const auto info = authority.Info();
  auto detail = Value::Object();
  detail.Set("subject", Value::String(info.subject));
  detail.Set("issuer", Value::String(info.issuer));
  detail.Set("validFrom", Value::String(info.valid_from));
  detail.Set("validTo", Value::String(info.valid_to));
  detail.Set("sha256", Value::String(info.sha256));
  detail.Set("valid", Value::Bool(info.is_ca && info.valid_now));
  detail.Set("canRestore", Value::Bool(can_restore));
  // HarmonyOS does not let a third-party app read the user/system trust store,
  // so trust stays explicitly undetected: the UI must ask the user to verify
  // the SHA-256 fingerprint in Settings instead of claiming a trusted CA.
  detail.Set("trust", Value::String("unverified"));
  detail.Set("trustDetectable", Value::Bool(false));
  detail.Set("leafValidityHours", Value::Integer(24));
  detail.Set("chainIncluded", Value::Bool(true));
  auto result = Value::Object();
  result.Set("version", Value::Integer(1)); result.Set("feature", Value::String("certificates"));
  for (const auto* name : {"fields", "items", "actions"}) result.Set(name, Value::Array());
  for (const auto* name : {"token", "target", "route", "routeTarget"}) result.Set(name, Value::String(""));
  result.Set("output", Value::String(json::Serialize(detail)));
  result.Set("selected", Value::Integer(-1)); result.Set("offset", Value::Integer(0)); result.Set("total", Value::Integer(0));
  result.Set("connected", Value::Bool(false));
  for (const auto* action : {"get", "generate_ca", "export_ca"})
    result.Find("actions")->Push(Value::String(action));
  if (can_restore) result.Find("actions")->Push(Value::String("restore_ca"));
  return result;
}
}  // namespace

void NativeBackend::CommitCertificate(const tls::CertificateMaterial& material, bool backup) {
  Validate(material);
  std::vector<storage::TxEntry> entries;
  const auto old_folder = root_ + "/.native-ca-previous";
  const auto transaction_root = root_ + "/.native-transactions";
  std::error_code error;
  std::filesystem::create_directories(transaction_root, error);
  if (error) throw std::runtime_error("ca_directory_create_failed");
  std::filesystem::permissions(transaction_root, std::filesystem::perms::owner_all, error);
  if (error) throw std::runtime_error("ca_directory_permission_failed");
  if (backup) {
    std::string old_cert, old_key;
    if (!storage::ReadFileBytes(root_ + "/ca.crt", &old_cert) ||
        !storage::ReadFileBytes(root_ + "/ca_key.pem", &old_key)) throw std::runtime_error("ca_backup_read_failed");
    std::filesystem::create_directories(old_folder, error);
    if (error) throw std::runtime_error("ca_directory_create_failed");
    std::filesystem::permissions(old_folder, std::filesystem::perms::owner_all, error);
    if (error) throw std::runtime_error("ca_directory_permission_failed");
    entries.push_back({old_folder + "/ca.crt", old_cert});
    entries.push_back({old_folder + "/ca_key.pem", old_key});
  }
  entries.push_back({root_ + "/ca.crt", material.cert_pem});
  entries.push_back({root_ + "/ca_key.pem", material.key_pem});
  const auto txid = "ca-" + std::to_string(NowMs()) + "-" + std::to_string(++certificate_sequence_);
  auto prepared = storage::PrepareTransaction(transaction_root, txid, version_, entries);
  if (prepared.status != storage::TxStatus::kOk) throw std::runtime_error("ca_prepare_failed");
  auto committed = storage::CommitTransaction(transaction_root, txid);
  if (committed.status != storage::TxStatus::kOk) {
    auto rollback = storage::RollbackTransaction(transaction_root, txid);
    throw std::runtime_error(rollback.status == storage::TxStatus::kOk ? "ca_commit_failed" : "ca_rollback_failed");
  }
  std::string load_error;
  std::filesystem::permissions(root_ + "/ca_key.pem", std::filesystem::perms::owner_read | std::filesystem::perms::owner_write, error);
  if (error || !authority_.Load(material.cert_pem, material.key_pem, &load_error)) {
    auto rollback = storage::RollbackTransaction(transaction_root, txid);
    throw std::runtime_error(rollback.status == storage::TxStatus::kOk ? "ca_activate_failed" : "ca_rollback_failed");
  }
}

std::string NativeBackend::CertificateEditor(const json::Value& query) {
  std::lock_guard<std::recursive_mutex> lock(control_);
  if (closed_.load()) throw std::runtime_error("runtime_closed");
  auto action = Text(query, "action", "get");
  const auto target = Text(query, "target");
  std::string error;
  if (action == "generate_ca") {
    tls::CertificateAuthority candidate;
    tls::CertificateMaterial material;
    if (!candidate.Generate(&error) || !candidate.ExportMaterial(&material, &error)) throw std::runtime_error("ca_generation_failed");
    CommitCertificate(material, true);
  } else if (action == "restore_ca") {
    tls::CertificateMaterial material;
    if (!storage::ReadFileBytes(root_ + "/.native-ca-previous/ca.crt", &material.cert_pem) ||
        !storage::ReadFileBytes(root_ + "/.native-ca-previous/ca_key.pem", &material.key_pem)) throw std::runtime_error("ca_backup_missing");
    CommitCertificate(material, false);
  } else if (action == "export_ca") {
    tls::CertificateMaterial material;
    if (!authority_.ExportMaterial(&material, &error)) throw std::runtime_error(error);
    const auto path = ManagedPath(target, root_ + "/exports");
    if (material.cert_pem.empty() || !storage::AtomicWriteFile(path, material.cert_pem, false).ok()) throw std::runtime_error("ca_export_write_failed");
    std::error_code code;
    std::filesystem::permissions(path, std::filesystem::perms::owner_read | std::filesystem::perms::owner_write, code);
    if (code) throw std::runtime_error("ca_export_permission_failed");
  } else if (action != "get") throw std::runtime_error("unknown_certificate_action");
  const bool can_restore = std::filesystem::exists(root_ + "/.native-ca-previous/ca.crt") &&
                           std::filesystem::exists(root_ + "/.native-ca-previous/ca_key.pem");
  return json::Serialize(State(authority_, can_restore));
}
}  // namespace aquascope::runtime
