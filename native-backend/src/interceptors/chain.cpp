#include "chain.h"

#include <algorithm>
#include <atomic>
#include <mutex>

namespace aquascope::interceptors {
namespace {

struct Frozen {
  std::shared_ptr<Interceptor> interceptor;
  int priority = 0;
  uint64_t registration_index = 0;
};

}  // namespace

const char* HookName(Hook hook) {
  switch (hook) {
    case Hook::kPreConnect:
      return "preConnect";
    case Hook::kOnRequest:
      return "onRequest";
    case Hook::kExecute:
      return "execute";
    case Hook::kOnResponse:
      return "onResponse";
    case Hook::kOnError:
      return "onError";
    case Hook::kOnRequestHead:
      return "onRequestHead";
    default:
      return "unknown";
  }
}

InterceptorChain::InterceptorChain() {
  snapshot_ = std::make_shared<const Snapshot>();
}

void InterceptorChain::Add(std::shared_ptr<Interceptor> interceptor) {
  std::lock_guard<std::mutex> guard(mutex_);
  pending_.emplace_back(registration_index_++, std::move(interceptor));
}

uint64_t InterceptorChain::Apply(
    std::vector<std::shared_ptr<Interceptor>> interceptors, uint64_t version) {
  std::lock_guard<std::mutex> guard(mutex_);
  std::vector<Frozen> frozen;
  frozen.reserve(interceptors.size());
  for (std::size_t index = 0; index < interceptors.size(); ++index) {
    frozen.push_back({interceptors[index], interceptors[index]->priority(),
                      index});
  }
  std::stable_sort(frozen.begin(), frozen.end(),
                   [](const Frozen& left, const Frozen& right) {
                     if (left.priority != right.priority) {
                       return left.priority < right.priority;
                     }
                     return left.registration_index < right.registration_index;
                   });
  auto snapshot = std::make_shared<Snapshot>();
  snapshot->version = version;
  for (const Frozen& item : frozen) {
    snapshot->interceptors.push_back(item.interceptor);
  }
  snapshot_ = snapshot;
  return version;
}

uint64_t InterceptorChain::AppliedVersion() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return snapshot_ != nullptr ? snapshot_->version : 0;
}

std::size_t InterceptorChain::Size() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return snapshot_ != nullptr && !snapshot_->interceptors.empty()
             ? snapshot_->interceptors.size() : pending_.size();
}

std::shared_ptr<InterceptorChain> InterceptorChain::Freeze() const {
  auto frozen=std::make_shared<InterceptorChain>();
  frozen->snapshot_=Load();
  return frozen;
}

std::shared_ptr<const InterceptorChain::Snapshot> InterceptorChain::Load()
    const {
  std::lock_guard<std::mutex> guard(mutex_);
  return snapshot_;
}

ChainResult InterceptorChain::Run(Hook hook, Exchange* exchange) const {
  if (exchange == nullptr) {
    return ChainResult::kContinue;
  }
  const std::shared_ptr<const Snapshot> snapshot = Load();
  if (snapshot == nullptr) {
    return ChainResult::kContinue;
  }
  exchange->applied_version = snapshot->version;
  for (const auto& interceptor : snapshot->interceptors) {
    exchange->trace.push_back(std::string(HookName(hook)) + ":" +
                              interceptor->name());
    std::string error;
    bool short_circuit = false;
    try {
      short_circuit = interceptor->Run(hook, exchange, &error);
      if (!error.empty()) exchange->error += "interceptor_error:" + interceptor->name() + ":" + error + ";";
    } catch (const std::exception& exception) {
      exchange->error += std::string("interceptor_error:") +
                         interceptor->name() + ":" + exception.what() + ";";
      continue;
    } catch (...) {
      exchange->error +=
          std::string("interceptor_error:") + interceptor->name() + ";";
      continue;
    }
    if (short_circuit) {
      if (hook == Hook::kOnRequest || hook == Hook::kExecute) {
        exchange->upstream_connections = 0;
      }
      return ChainResult::kShortCircuit;
    }
  }
  return ChainResult::kContinue;
}

}  // namespace aquascope::interceptors
