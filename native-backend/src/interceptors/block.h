#ifndef AQUASCOPE_INTERCEPTORS_BLOCK_H
#define AQUASCOPE_INTERCEPTORS_BLOCK_H

#include <string>
#include <vector>

#include "chain.h"
#include "../storage/json_value.h"

namespace aquascope::interceptors {

enum class BlockTarget { kRequest = 0, kResponse = 1 };

struct BlockRule {
  std::string url;
  BlockTarget target = BlockTarget::kRequest;
  bool enabled = true;
};

class BlockTable {
 public:
  static bool Load(const json::Value& document, BlockTable* out,
                   std::string* error);
  void Add(BlockRule rule);
  bool Blocks(const std::string& url, BlockTarget target) const;
  bool enabled() const { return enabled_; }
  void SetEnabled(bool enabled) { enabled_ = enabled; }

 private:
  bool enabled_ = true;
  std::vector<BlockRule> rules_;
};

class BlockInterceptor : public Interceptor {
 public:
  explicit BlockInterceptor(BlockTable table);
  std::string name() const override { return "block"; }
  int priority() const override { return 1000; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override;

 private:
  BlockTable table_;
};

}  // namespace aquascope::interceptors

#endif