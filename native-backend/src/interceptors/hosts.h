#ifndef AQUASCOPE_INTERCEPTORS_HOSTS_H
#define AQUASCOPE_INTERCEPTORS_HOSTS_H

#include <string>
#include <vector>

#include "chain.h"
#include "../storage/json_value.h"

namespace aquascope::interceptors {

struct HostsEntry {
  std::string id;
  std::string parent;
  std::string host;
  std::string to_address;
  bool enabled = true;
  bool is_folder = false;
};

class HostsTable {
 public:
  static bool Load(const json::Value& document, HostsTable* out,
                   std::string* error);
  void Add(HostsEntry entry);
  std::string Resolve(const std::string& host) const;
  bool enabled() const { return enabled_; }
  void SetEnabled(bool enabled) { enabled_ = enabled; }
  const std::vector<HostsEntry>& entries() const { return entries_; }

 private:
  bool enabled_ = true;
  std::vector<HostsEntry> entries_;
};

std::string ReplaceUrlHost(const std::string& url, const std::string& host);

class HostsInterceptor : public Interceptor {
 public:
  explicit HostsInterceptor(HostsTable table);
  std::string name() const override { return "hosts"; }
  int priority() const override { return -1000; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override;

 private:
  HostsTable table_;
};

}  // namespace aquascope::interceptors

#endif