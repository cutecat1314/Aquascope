#ifndef AQUASCOPE_STORAGE_TRANSACTION_STORE_H
#define AQUASCOPE_STORAGE_TRANSACTION_STORE_H

#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::storage {

struct TxEntry {
  std::string target_path;
  std::string content;
};

enum class TxStatus {
  kOk = 0,
  kInvalidArgument = 1,
  kNotFound = 2,
  kPrepareFailed = 3,
  kCommitFailed = 4,
  kRollbackFailed = 5,
  kRecoverFailed = 6,
  kAlreadyCommitted = 7,
};

struct TxReport {
  TxStatus status = TxStatus::kOk;
  std::string txid;
  std::string error;
  uint64_t base_version = 0;
  uint64_t applied_version = 0;
  std::vector<std::string> applied;
  std::vector<std::string> rolled_back;
  bool failed_state = false;
};

TxReport PrepareTransaction(const std::string& transaction_root,
                            const std::string& txid, uint64_t base_version,
                            const std::vector<TxEntry>& entries);

TxReport CommitTransaction(const std::string& transaction_root,
                           const std::string& txid);

TxReport RollbackTransaction(const std::string& transaction_root,
                             const std::string& txid);

TxReport RecoverTransactions(const std::string& transaction_root);

const char* TxStatusString(TxStatus status);

}  // namespace aquascope::storage

#endif