#include "atomic_file.h"
#include "json_value.h"
#include "transaction_store.h"

#include <cstdio>
#include <filesystem>
#include <functional>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string g_root;

void ResetRoot() {
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  std::filesystem::create_directories(g_root, error);

}

std::string Path(const std::string& name) { return g_root + "/" + name; }

std::string Read(const std::string& path) {
  std::string content;
  aquascope::storage::ReadFileBytes(path, &content);
  return content;
}

void Write(const std::string& path, const std::string& content) {
  const auto result = aquascope::storage::AtomicWriteFile(path, content, false);
  Check(result.ok(), "test file write");
}

bool Contains(const std::string& text, const std::string& needle) {
  return text.find(needle) != std::string::npos;
}

bool EditJournal(const std::string& txid,
                 const std::function<void(aquascope::json::Value*)>& edit) {
  const std::string path = Path("transactions/" + txid + "/journal.json");
  aquascope::json::Value root;
  const auto parsed = aquascope::json::Parse(Read(path), &root);
  if (!parsed.ok) {
    return false;
  }
  edit(&root);
  return aquascope::storage::AtomicWriteFile(path, aquascope::json::Serialize(root),
                                            false)
      .ok();
}

void TestAtomicWrite() {
  ResetRoot();
  const std::string target = Path("config.cnf");
  Write(target, "old");
  const auto result = aquascope::storage::AtomicWriteFile(target, "new", true);
  Check(result.ok(), "atomic write succeeds");
  Check(Read(target) == "new", "atomic write replaces content");
  Check(Read(target + ".bak") == "old", "backup keeps previous content");

  std::error_code error;
  bool temporary_left = false;
  for (const auto& item : std::filesystem::directory_iterator(g_root, error)) {
    if (item.path().filename().string().find(".tmp.") != std::string::npos) {
      temporary_left = true;
    }
  }
  Check(!temporary_left, "no temporary file left after success");

  Check(aquascope::storage::AtomicWriteFile(g_root, "x", false).status ==
            aquascope::storage::AtomicStatus::kInvalidArgument,
        "directory target rejected");
  Check(aquascope::storage::AtomicWriteFile(Path("nested/dir/file.cnf"), "nested",
                                           false)
            .ok(),
        "parent directories created");
  Check(Read(Path("nested/dir/file.cnf")) == "nested", "nested content written");
}

void TestPrepareCommit() {
  ResetRoot();
  Write(Path("a.cnf"), "A1");
  Write(Path("b.cnf"), "B1");
  const std::vector<aquascope::storage::TxEntry> entries = {
      {Path("a.cnf"), "A2"},
      {Path("b.cnf"), "B2"},
  };
  const auto prepared =
      aquascope::storage::PrepareTransaction(Path("transactions"), "tx1", 7, entries);
  Check(prepared.status == aquascope::storage::TxStatus::kOk, "prepare succeeds");
  Check(prepared.base_version == 7 && prepared.applied_version == 0,
        "prepare does not advance applied version");
  Check(std::filesystem::exists(Path("transactions/tx1/0.staged")),
        "staging file written");
  Check(Read(Path("a.cnf")) == "A1", "prepare does not touch target");

  const auto committed =
      aquascope::storage::CommitTransaction(Path("transactions"), "tx1");
  Check(committed.status == aquascope::storage::TxStatus::kOk, "commit succeeds");
  Check(committed.applied_version == 8, "commit advances applied version");
  Check(committed.applied.size() == 2, "both entries applied");
  Check(Read(Path("a.cnf")) == "A2" && Read(Path("b.cnf")) == "B2",
        "targets replaced");
  Check(Contains(Read(Path("transactions/tx1/journal.json")),
                 "\"state\":\"committed\""),
        "journal marked committed");
  Check(Read(Path("transactions/tx1/0.bak")) == "A1",
        "backup preserves old configuration");
  Check(!std::filesystem::exists(Path("transactions/tx1/0.staged")),
        "staging consumed on commit");

  const auto again =
      aquascope::storage::CommitTransaction(Path("transactions"), "tx1");
  Check(again.status == aquascope::storage::TxStatus::kAlreadyCommitted,
        "second commit reports already committed");
  Check(again.applied_version == 8, "idempotent applied version");
}

void TestRecoverPrepared() {
  ResetRoot();
  Write(Path("a.cnf"), "A1");
  const std::vector<aquascope::storage::TxEntry> entries = {{Path("a.cnf"), "A2"}};
  aquascope::storage::PrepareTransaction(Path("transactions"), "tx2", 1, entries);
  Check(Read(Path("a.cnf")) == "A1", "prepared target untouched");

  const auto recovered =
      aquascope::storage::RecoverTransactions(Path("transactions"));
  Check(recovered.status == aquascope::storage::TxStatus::kOk, "recover succeeds");
  Check(recovered.rolled_back.empty(),
        "prepared transaction needs no data rollback");
  Check(!recovered.failed_state, "prepared recovery stays healthy");
  Check(Read(Path("a.cnf")) == "A1", "target stays old after recovery");
  Check(!std::filesystem::exists(Path("transactions/tx2")),
        "staging directory removed");
}

void TestRecoverCommitting() {
  ResetRoot();
  Write(Path("c.cnf"), "C1");
  const std::vector<aquascope::storage::TxEntry> entries = {{Path("c.cnf"), "C2"}};
  aquascope::storage::PrepareTransaction(Path("transactions"), "tx3", 2, entries);
  std::filesystem::copy_file(Path("c.cnf"), Path("transactions/tx3/0.bak"));
  Write(Path("c.cnf"), "C2");
  Check(EditJournal("tx3", [](aquascope::json::Value* root) {
          root->Set("state", aquascope::json::Value::String("committing"));
          auto* entries = root->Find("entries");
          auto* first = &entries->array[0];
          first->Set("replaced", aquascope::json::Value::Bool(true));
          first->Set("backup_done", aquascope::json::Value::Bool(true));
        }),
        "journal edited to committing");

  const auto recovered =
      aquascope::storage::RecoverTransactions(Path("transactions"));
  Check(recovered.status == aquascope::storage::TxStatus::kOk,
        "committing recovery succeeds");
  Check(Read(Path("c.cnf")) == "C1", "committing transaction rolled back to backup");
}

void TestRecoverCommitted() {
  ResetRoot();
  Write(Path("d.cnf"), "D1");
  const std::vector<aquascope::storage::TxEntry> entries = {{Path("d.cnf"), "D2"}};
  aquascope::storage::PrepareTransaction(Path("transactions"), "tx4", 3, entries);
  Check(EditJournal("tx4", [](aquascope::json::Value* root) {
          root->Set("state", aquascope::json::Value::String("committed"));
        }),
        "journal edited to committed");

  const auto recovered =
      aquascope::storage::RecoverTransactions(Path("transactions"));
  Check(recovered.status == aquascope::storage::TxStatus::kOk,
        "committed recovery succeeds");
  Check(Read(Path("d.cnf")) == "D2", "committed transaction finished");
  Check(recovered.applied.size() == 1, "committed entry applied on recovery");
}

void TestRollback() {
  ResetRoot();
  Write(Path("e.cnf"), "E1");
  aquascope::storage::PrepareTransaction(Path("transactions"), "tx5", 4,
                                        {{Path("e.cnf"), "E2"}});
  aquascope::storage::CommitTransaction(Path("transactions"), "tx5");
  Check(Read(Path("e.cnf")) == "E2", "committed before rollback");

  const auto rolled =
      aquascope::storage::RollbackTransaction(Path("transactions"), "tx5");
  Check(rolled.status == aquascope::storage::TxStatus::kOk, "rollback succeeds");
  Check(Read(Path("e.cnf")) == "E1", "rollback restores old content");
  Check(rolled.rolled_back.size() == 1, "rollback reports entry");
  Check(!std::filesystem::exists(Path("transactions/tx5")),
        "transaction directory removed after rollback");
}

void TestCorruptJournalIsFailed() {
  ResetRoot();
  std::filesystem::create_directories(Path("transactions/txbad"));
  Write(Path("transactions/txbad/journal.json"), "not-json");
  const auto recovered =
      aquascope::storage::RecoverTransactions(Path("transactions"));
  Check(recovered.status == aquascope::storage::TxStatus::kRecoverFailed,
        "corrupt journal reports recover failed");
  Check(recovered.failed_state, "recover failure enters failed state");
  Check(std::filesystem::exists(Path("transactions/txbad/journal.json")),
        "corrupt journal preserved as evidence");

  const auto missing =
      aquascope::storage::RecoverTransactions(Path("no-transactions"));
  Check(missing.status == aquascope::storage::TxStatus::kNotFound,
        "missing transaction root reported");

  const auto bad_id = aquascope::storage::PrepareTransaction(
      Path("transactions"), "../escape", 0, {{Path("x"), "y"}});
  Check(bad_id.status == aquascope::storage::TxStatus::kInvalidArgument,
        "unsafe transaction id rejected");
}

void TestNewFileWithoutBackup() {
  ResetRoot();
  const std::vector<aquascope::storage::TxEntry> entries = {
      {Path("created.cnf"), "NEW"}};
  aquascope::storage::PrepareTransaction(Path("transactions"), "tx6", 5, entries);
  aquascope::storage::CommitTransaction(Path("transactions"), "tx6");
  Check(Read(Path("created.cnf")) == "NEW", "new file committed");
  const auto rolled =
      aquascope::storage::RollbackTransaction(Path("transactions"), "tx6");
  Check(rolled.status == aquascope::storage::TxStatus::kOk,
        "rollback of created file succeeds");
  Check(!std::filesystem::exists(Path("created.cnf")),
        "created file removed on rollback");
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_tx_probe").string();
  TestAtomicWrite();
  TestPrepareCommit();
  TestRecoverPrepared();
  TestRecoverCommitting();
  TestRecoverCommitted();
  TestRollback();
  TestCorruptJournalIsFailed();
  TestNewFileWithoutBackup();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d transaction check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Transaction checks passed\n");
  return 0;
}