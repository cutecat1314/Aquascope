#include "transaction_store.h"

#include "atomic_file.h"
#include "json_value.h"
#include "sha256.h"

#include <cctype>
#include <cstdio>
#include <filesystem>
#include <system_error>

namespace aquascope::storage {
namespace {

struct JournalEntry {
  std::string target;
  std::string staging;
  std::string backup;
  std::string old_sha256;
  std::string new_sha256;
  bool replaced = false;
  bool backup_done = false;
};

struct JournalData {
  std::string txid;
  std::string state;
  uint64_t base_version = 0;
  std::vector<JournalEntry> entries;
};

bool SafeTxid(const std::string& value) {
  if (value.empty() || value.size() > 64 || value == "." || value == "..") {
    return false;
  }
  for (const char ch : value) {
    const unsigned char uch = static_cast<unsigned char>(ch);
    if (!(std::isalnum(uch) || ch == '_' || ch == '-')) {
      return false;
    }
  }
  return true;
}

std::string Join(const std::string& left, const std::string& right) {
  return left + "/" + right;
}

bool Exists(const std::string& path) {
  std::error_code error;
  return std::filesystem::exists(path, error);
}

void RemoveAll(const std::string& path) {
  std::error_code error;
  std::filesystem::remove_all(path, error);
}

bool CopyBytes(const std::string& from, const std::string& to) {
  std::string content;
  if (!ReadFileBytes(from, &content)) {
    return false;
  }
  std::FILE* file = std::fopen(to.c_str(), "wb");
  if (file == nullptr) {
    return false;
  }
  const bool ok =
      (content.empty() ||
       std::fwrite(content.data(), 1, content.size(), file) == content.size());
  std::fclose(file);
  return ok;
}

std::string HashFile(const std::string& path) {
  std::string content;
  if (!ReadFileBytes(path, &content)) {
    return "";
  }
  return crypto::Sha256Hex(content);
}

TxReport Failure(TxStatus status, const std::string& txid,
                 const char* error) {
  TxReport report;
  report.status = status;
  report.txid = txid;
  report.error = error;
  return report;
}

json::Value BuildJournal(const std::string& txid, const std::string& state,
                         uint64_t base_version,
                         const std::vector<JournalEntry>& entries) {
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("txid", json::Value::String(txid));
  root.Set("state", json::Value::String(state));
  root.Set("base_version", json::Value::Integer(static_cast<int64_t>(base_version)));
  json::Value list = json::Value::Array();
  for (const JournalEntry& entry : entries) {
    json::Value item = json::Value::Object();
    item.Set("target", json::Value::String(entry.target));
    item.Set("staging", json::Value::String(entry.staging));
    item.Set("backup", json::Value::String(entry.backup));
    item.Set("old_sha256",
             entry.old_sha256.empty() ? json::Value::Null()
                                      : json::Value::String(entry.old_sha256));
    item.Set("new_sha256", json::Value::String(entry.new_sha256));
    item.Set("replaced", json::Value::Bool(entry.replaced));
    item.Set("backup_done", json::Value::Bool(entry.backup_done));
    list.Push(item);
  }
  root.Set("entries", list);
  return root;
}

bool WriteJournal(const std::string& tx_dir, const std::string& txid,
                  const std::string& state, uint64_t base_version,
                  const std::vector<JournalEntry>& entries) {
  const json::Value root = BuildJournal(txid, state, base_version, entries);
  return AtomicWriteFile(Join(tx_dir, "journal.json"), json::Serialize(root), false)
      .ok();
}

bool LoadJournal(const std::string& tx_dir, JournalData* data,
                 std::string* error) {
  std::string text;
  if (!ReadFileBytes(Join(tx_dir, "journal.json"), &text)) {
    *error = "journal_missing";
    return false;
  }
  json::Value root;
  const json::ParseResult parsed = json::Parse(text, &root);
  if (!parsed.ok || !root.IsObject()) {
    *error = "journal_corrupt";
    return false;
  }
  const json::Value* txid = root.Find("txid");
  const json::Value* state = root.Find("state");
  const json::Value* base = root.Find("base_version");
  const json::Value* entries = root.Find("entries");
  if (txid == nullptr || state == nullptr || base == nullptr ||
      entries == nullptr || !entries->IsArray()) {
    *error = "journal_incomplete";
    return false;
  }
  data->txid = txid->AsString("");
  data->state = state->AsString("");
  data->base_version = static_cast<uint64_t>(base->AsInt(0));
  data->entries.clear();
  for (const json::Value& item : entries->array) {
    if (!item.IsObject()) {
      *error = "journal_entry_invalid";
      return false;
    }
    JournalEntry entry;
    entry.target = item.Find("target") != nullptr ? item.Find("target")->AsString("") : "";
    entry.staging = item.Find("staging") != nullptr ? item.Find("staging")->AsString("") : "";
    entry.backup = item.Find("backup") != nullptr ? item.Find("backup")->AsString("") : "";
    entry.old_sha256 =
        item.Find("old_sha256") != nullptr && !item.Find("old_sha256")->IsNull()
            ? item.Find("old_sha256")->AsString("")
            : "";
    entry.new_sha256 =
        item.Find("new_sha256") != nullptr ? item.Find("new_sha256")->AsString("") : "";
    entry.replaced = item.Find("replaced") != nullptr &&
                     item.Find("replaced")->AsBool(false);
    entry.backup_done = item.Find("backup_done") != nullptr &&
                        item.Find("backup_done")->AsBool(false);
    if (entry.target.empty() || entry.staging.empty() || entry.backup.empty()) {
      *error = "journal_entry_incomplete";
      return false;
    }
    data->entries.push_back(std::move(entry));
  }
  return true;
}

bool RollbackInternal(const std::string& tx_dir, JournalData* data,
                      TxReport* report) {
  bool ok = true;
  for (auto it = data->entries.rbegin(); it != data->entries.rend(); ++it) {
    JournalEntry& entry = *it;
    if (entry.replaced) {
      if (entry.backup_done && Exists(entry.backup)) {
        if (!ReplaceFileAtomic(entry.backup, entry.target)) {
          ok = false;
          report->error = "restore_failed";
        }
      } else if (entry.old_sha256.empty()) {
        std::error_code error;
        std::filesystem::remove(entry.target, error);
        if (error) {
          ok = false;
          report->error = "remove_created_failed";
        }
      } else {
        ok = false;
        report->error = "backup_missing";
      }
      report->rolled_back.push_back(entry.target);
    }
    std::error_code error;
    std::filesystem::remove(entry.staging, error);
  }
  if (ok) {
    RemoveAll(tx_dir);
  }
  return ok;
}

}  // namespace

const char* TxStatusString(TxStatus status) {
  switch (status) {
    case TxStatus::kOk:
      return "ok";
    case TxStatus::kInvalidArgument:
      return "invalid_argument";
    case TxStatus::kNotFound:
      return "not_found";
    case TxStatus::kPrepareFailed:
      return "prepare_failed";
    case TxStatus::kCommitFailed:
      return "commit_failed";
    case TxStatus::kRollbackFailed:
      return "rollback_failed";
    case TxStatus::kRecoverFailed:
      return "recover_failed";
    case TxStatus::kAlreadyCommitted:
      return "already_committed";
    default:
      return "unknown_status";
  }
}

TxReport PrepareTransaction(const std::string& transaction_root,
                            const std::string& txid, uint64_t base_version,
                            const std::vector<TxEntry>& entries) {
  if (!SafeTxid(txid) || entries.empty()) {
    return Failure(TxStatus::kInvalidArgument, txid, "invalid_arguments");
  }
  for (const TxEntry& entry : entries) {
    if (entry.target_path.empty()) {
      return Failure(TxStatus::kInvalidArgument, txid, "empty_target");
    }
  }
  const std::string tx_dir = Join(transaction_root, txid);
  if (Exists(Join(tx_dir, "journal.json"))) {
    return Failure(TxStatus::kInvalidArgument, txid, "transaction_exists");
  }
  if (!EnsureDirectory(tx_dir).ok()) {
    return Failure(TxStatus::kPrepareFailed, txid, "mkdir_failed");
  }

  std::vector<JournalEntry> journal_entries;
  for (std::size_t index = 0; index < entries.size(); ++index) {
    JournalEntry entry;
    entry.target = entries[index].target_path;
    entry.staging = Join(tx_dir, std::to_string(index) + ".staged");
    entry.backup = Join(tx_dir, std::to_string(index) + ".bak");
    entry.new_sha256 = crypto::Sha256Hex(entries[index].content);
    entry.old_sha256 = Exists(entry.target) ? HashFile(entry.target) : "";
    const AtomicResult staged =
        AtomicWriteFile(entry.staging, entries[index].content, false);
    if (!staged.ok()) {
      RemoveAll(tx_dir);
      return Failure(TxStatus::kPrepareFailed, txid, staged.error.c_str());
    }
    journal_entries.push_back(std::move(entry));
  }

  if (!WriteJournal(tx_dir, txid, "prepared", base_version, journal_entries)) {
    RemoveAll(tx_dir);
    return Failure(TxStatus::kPrepareFailed, txid, "journal_write_failed");
  }
  TxReport report;
  report.txid = txid;
  report.base_version = base_version;
  return report;
}

TxReport CommitTransaction(const std::string& transaction_root,
                           const std::string& txid) {
  if (!SafeTxid(txid)) {
    return Failure(TxStatus::kInvalidArgument, txid, "invalid_txid");
  }
  const std::string tx_dir = Join(transaction_root, txid);
  JournalData data;
  std::string error;
  if (!LoadJournal(tx_dir, &data, &error)) {
    return Failure(Exists(tx_dir) ? TxStatus::kCommitFailed : TxStatus::kNotFound,
                   txid, error.c_str());
  }
  TxReport report;
  report.txid = txid;
  report.base_version = data.base_version;
  if (data.state == "committed") {
    report.status = TxStatus::kAlreadyCommitted;
    report.applied_version = data.base_version + 1;
    return report;
  }

  data.state = "committing";
  if (!WriteJournal(tx_dir, txid, data.state, data.base_version, data.entries)) {
    return Failure(TxStatus::kCommitFailed, txid, "journal_write_failed");
  }

  for (JournalEntry& entry : data.entries) {
    if (!entry.backup_done && Exists(entry.target)) {
      if (!CopyBytes(entry.target, entry.backup)) {
        return Failure(TxStatus::kCommitFailed, txid, "backup_failed");
      }
      entry.backup_done = true;
      WriteJournal(tx_dir, txid, data.state, data.base_version, data.entries);
    }
    if (!ReplaceFileAtomic(entry.staging, entry.target)) {
      WriteJournal(tx_dir, txid, data.state, data.base_version, data.entries);
      return Failure(TxStatus::kCommitFailed, txid, "replace_failed");
    }
    entry.replaced = true;
    report.applied.push_back(entry.target);
    WriteJournal(tx_dir, txid, data.state, data.base_version, data.entries);
  }

  data.state = "committed";
  if (!WriteJournal(tx_dir, txid, data.state, data.base_version, data.entries)) {
    return Failure(TxStatus::kCommitFailed, txid, "journal_write_failed");
  }
  report.applied_version = data.base_version + 1;
  return report;
}

TxReport RollbackTransaction(const std::string& transaction_root,
                             const std::string& txid) {
  if (!SafeTxid(txid)) {
    return Failure(TxStatus::kInvalidArgument, txid, "invalid_txid");
  }
  const std::string tx_dir = Join(transaction_root, txid);
  JournalData data;
  std::string error;
  if (!LoadJournal(tx_dir, &data, &error)) {
    return Failure(Exists(tx_dir) ? TxStatus::kRollbackFailed : TxStatus::kNotFound,
                   txid, error.c_str());
  }
  TxReport report;
  report.txid = txid;
  report.base_version = data.base_version;
  if (!RollbackInternal(tx_dir, &data, &report)) {
    report.status = TxStatus::kRollbackFailed;
    report.failed_state = true;
    return report;
  }
  report.status = TxStatus::kOk;
  return report;
}

TxReport RecoverTransactions(const std::string& transaction_root) {
  if (!Exists(transaction_root)) {
    return Failure(TxStatus::kNotFound, "", "transaction_root_missing");
  }
  TxReport report;
  bool failed = false;
  std::error_code error;
  for (const auto& item : std::filesystem::directory_iterator(transaction_root, error)) {
    if (error) {
      failed = true;
      report.error = "iterate_failed";
      break;
    }
    if (!item.is_directory(error) || error) {
      continue;
    }
    const std::string tx_dir = item.path().string();
    JournalData data;
    std::string load_error;
    if (!LoadJournal(tx_dir, &data, &load_error)) {
      failed = true;
      report.error = load_error;
      continue;
    }
    if (data.state == "committed") {
      bool complete = true;
      for (JournalEntry& entry : data.entries) {
        if (!Exists(entry.staging)) {
          continue;
        }
        if (!ReplaceFileAtomic(entry.staging, entry.target)) {
          complete = false;
          report.error = "recover_replace_failed";
          break;
        }
        report.applied.push_back(entry.target);
      }
      if (!complete) {
        failed = true;
        continue;
      }
      RemoveAll(tx_dir);
      continue;
    }
    if (!RollbackInternal(tx_dir, &data, &report)) {
      failed = true;
    }
  }
  report.status = failed ? TxStatus::kRecoverFailed : TxStatus::kOk;
  report.failed_state = failed;
  return report;
}

}  // namespace aquascope::storage