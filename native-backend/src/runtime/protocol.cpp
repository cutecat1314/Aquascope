#include "protocol.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <deque>
#include <future>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>
#include <vector>

#include "../http2/connection.h"
#include "../http2/translate.h"
#include "../streams/mqtt.h"
#include "../streams/sse.h"
#include "../streams/ws.h"
#include "json_helpers.h"

namespace aquascope::runtime {
class UpstreamH2Pool;

// Ordinary request/response bodies are still buffered for interceptors and
// capture. Keep that path bounded; SSE and other explicitly streamed response
// paths never append to these strings and are governed by idle timeouts and
// the capture body store instead. This matches http1::RunTransaction's 64 MiB
// ceiling and is not a new UI error-code contract.
constexpr std::size_t kMaxBufferedBodyBytes = 64u * 1024u * 1024u;

#ifndef NDEBUG
// Deterministic overflow tests do not allocate 64 MiB. This symbol exists in
// Debug host/test builds only; OHOS Release keeps the fixed ceiling.
std::size_t g_test_buffered_body_limit = kMaxBufferedBodyBytes;
std::size_t BufferedBodyLimit() { return g_test_buffered_body_limit; }
#else
std::size_t BufferedBodyLimit() { return kMaxBufferedBodyBytes; }
#endif

bool AppendBoundedBody(std::string* body, const std::string& bytes,
                       std::string* error, bool request = false) {
  const std::size_t limit = BufferedBodyLimit();
  if (bytes.size() > limit || body->size() > limit - bytes.size()) {
    *error = request ? "request_body_too_large" : "response_body_too_large";
    return false;
  }
  *body += bytes;
  return true;
}

// Trailer HEADERS after the final response headers are consumed for HPACK and
// connection state but are not forwarded as HTTP/1.1 trailer blocks yet. An
// explicit response-header marker keeps the loss visible in capture/HAR
// without changing existing HAR fields. Client serialization strips it.
constexpr const char* kTrailerDroppedHeader = "X-Aquascope-H2-Trailers-Dropped";

// One in-flight upstream stream. Frames for it are queued by whichever exchange
// thread is currently pumping the socket; the owning exchange drains the queue
// and runs response interceptors/SSE callbacks without holding the connection
// lock.
struct H2StreamCall {
  uint32_t id = 0;
  std::deque<http2::H2Event> events;
  bool failed = false;
  bool ended = false;
  bool reserved_slot = false;
  bool retry_safe = true;
  uint32_t trailers_dropped = 0;
  std::string error;
  std::chrono::steady_clock::time_point last_activity;
};

// One origin TCP/TLS connection whose ALPN result was h2. The H2Connection
// carries the HPACK encoder/decoder and flow-control windows, so it lives exactly
// as long as the socket. Multiple exchanges share it and own independent odd
// stream IDs. Lock order: pool mutex -> connection `mu`; `mu` -> `io_mutex`.
// The blocking socket read is performed by a single designated reader without
// holding `mu`, so slow consumers never block demultiplexing for other streams.
struct PooledH2Connection {
  std::unique_ptr<net::Stream> stream;
  http2::H2Connection connection{false};
  uint32_t next_stream_id = 1;
  bool initialized = false;
  std::atomic<bool> usable{true};
  std::chrono::steady_clock::time_point idle_since;
  std::string key;
  UpstreamH2Pool* owner = nullptr;

  std::mutex mu;
  std::mutex io_mutex;
  std::condition_variable changed;
  bool reading = false;
  static constexpr uint32_t kMaxStreamsPerOrigin = 100;
  // Before the peer's first SETTINGS arrive, only one stream may be in
  // flight. Once it is active, additional requests wait for the SETTINGS
  // round trip instead of opening extra connections (see Acquire).
  uint32_t max_concurrent = 1;
  bool settings_received = false;
  // Slots reserved by Acquire before the stream ID is assigned. Assigning IDs
  // only once the preface has been written keeps wire order strictly
  // increasing even when several exchanges race to start.
  uint32_t reserved = 0;
  std::map<uint32_t, std::shared_ptr<H2StreamCall>> calls;

  // `mu` must be held. Encoding and writing happen under the same lock because
  // HPACK dynamic-table insertion order must match the wire order of header
  // blocks from different threads.
  bool WriteLocked(const std::string& wire) {
    std::lock_guard<std::mutex> io(io_mutex);
    if (!stream || !stream->Write(wire)) {
      usable.store(false);
      return false;
    }
    return true;
  }

  void FailAllLocked(const std::string& why) {
    usable.store(false);
    for (auto& item : calls) {
      if (!item.second->ended && !item.second->failed) {
        item.second->failed = true;
        item.second->error = why;
      }
    }
  }

  void Release(const std::shared_ptr<H2StreamCall>& call);
};

enum class H2AcquireStatus { kReused, kCreate, kExhausted };

class UpstreamH2Pool {
 public:
  H2AcquireStatus Acquire(const std::string& key,
                          std::shared_ptr<PooledH2Connection>* out,
                          std::shared_ptr<H2StreamCall>* call,
                          std::string* error) {
    *out = nullptr;
    *call = nullptr;
    std::unique_lock<std::mutex> lock(mutex_);
    const auto deadline = std::chrono::steady_clock::now() + kAcquireTimeout;
    while (true) {
      auto& list = entries_[key];
      PruneLocked(list);
      // Decide sharing and "still negotiating" in ONE pass. The previous code
      // scanned entries twice: SETTINGS could arrive between the scans, so
      // the first pass saw an unnegotiated connection that could not take a
      // third stream while the second no longer saw `negotiating`, and the
      // pool opened a redundant parallel connection. PumpH2Events wakes us
      // on capacity changes, so waiting here is both safe and race-free.
      bool negotiating = false;
      for (const auto& entry : list) {
        if (!entry->usable.load()) continue;
        std::lock_guard<std::mutex> entry_lock(entry->mu);
        if (!entry->settings_received) negotiating = true;
        // Before SETTINGS, allow at most one stream but also admit waiters as
        // soon as the first exchange is pumping: it reads the preface
        // SETTINGS, after which the advertised capacity applies. Never open
        // a second connection merely because the first is still negotiating.
        const uint32_t used =
            static_cast<uint32_t>(entry->calls.size() + entry->reserved);
        const bool can_share =
            entry->settings_received
                ? used < entry->max_concurrent
                : used == 0 || (used == 1 && !entry->calls.empty());
        if (can_share && used < PooledH2Connection::kMaxStreamsPerOrigin) {
          auto stream = std::make_shared<H2StreamCall>();
          stream->last_activity = std::chrono::steady_clock::now();
          stream->reserved_slot = true;
          ++entry->reserved;
          *out = entry;
          *call = std::move(stream);
          return H2AcquireStatus::kReused;
        }
      }
      std::size_t global = 0;
      for (const auto& origin : entries_) global += origin.second.size();
      const bool first_connect_in_flight = list.empty() && pending_[key] > 0;
      if (!negotiating && !first_connect_in_flight &&
          list.size() + pending_[key] < kMaxPerOrigin &&
          global + pending_global_ < kMaxGlobal) {
        ++pending_[key];
        ++pending_global_;
        return H2AcquireStatus::kCreate;
      }
      if (global >= kMaxGlobal) EvictIdleOtherOriginsLocked(key);
      if (cv_.wait_until(lock, deadline) == std::cv_status::timeout) {
        if (error != nullptr) *error = "upstream_h2_pool_exhausted";
        return H2AcquireStatus::kExhausted;
      }
    }
  }

  // Takes ownership of a freshly negotiated h2 connection. Connections beyond
  // the hard per-origin/global caps are returned untracked: they serve this one
  // exchange and are never retained, so pool occupancy can never exceed the
  // limits. The returned entry is not checked out; streams are registered by
  // UpstreamH2.
  std::shared_ptr<PooledH2Connection> Adopt(const std::string& key,
                                            std::unique_ptr<net::Stream> s,
                                            bool reserved = false) {
    auto entry = std::make_shared<PooledH2Connection>();
    entry->stream = std::move(s);
    entry->idle_since = std::chrono::steady_clock::now();
    entry->key = key;
    std::lock_guard<std::mutex> lock(mutex_);
    if (reserved) ConsumeCreateLocked(key);
    auto& list = entries_[key];
    PruneLocked(list);
    std::size_t global = 0;
    for (const auto& origin : entries_) global += origin.second.size();
    if (list.size() >= kMaxPerOrigin || global >= kMaxGlobal) return entry;
    entry->owner = this;
    list.push_back(entry);
    cv_.notify_all();
    return entry;
  }

  // A reserved connection was never established (connect/TLS failure).
  void CancelCreate(const std::string& key) {
    std::lock_guard<std::mutex> lock(mutex_);
    ConsumeCreateLocked(key);
    cv_.notify_all();
  }

  // SETTINGS processed: capacity may have changed.
  void NotifyCapacity() { cv_.notify_all(); }

  void Retire(const std::shared_ptr<PooledH2Connection>& entry) {
    if (entry == nullptr) return;
    entry->usable.store(false);
    std::lock_guard<std::mutex> lock(mutex_);
    for (auto& origin : entries_) {
      auto& list = origin.second;
      list.erase(std::remove(list.begin(), list.end(), entry), list.end());
    }
    cv_.notify_all();
  }

  // Called after a stream releases its slot. `dead` means the connection can no
  // longer carry another stream; remove it from the pool without requiring the
  // caller to hold the connection lock.
  void NotifyReleased(PooledH2Connection* raw, bool dead) {
    if (dead) {
      std::lock_guard<std::mutex> lock(mutex_);
      for (auto& origin : entries_) {
        auto& list = origin.second;
        list.erase(std::remove_if(
                       list.begin(), list.end(),
                       [raw](const std::shared_ptr<PooledH2Connection>& item) {
                         return item.get() == raw;
                       }),
                   list.end());
      }
    }
    cv_.notify_all();
  }

  // Configuration changes can invalidate the trust material a connection was
  // opened with. Exchanges in flight keep their shared_ptr and fail or finish
  // normally; nothing new is handed out.
  std::size_t RetainedCount(const std::string& key) {
    std::lock_guard<std::mutex> lock(mutex_);
    const auto found = entries_.find(key);
    return found == entries_.end() ? 0 : found->second.size();
  }

  std::size_t RetainedForOrigin(const std::string& authority) {
    std::lock_guard<std::mutex> lock(mutex_);
    const std::string prefix = "https://" + authority;
    std::size_t total = 0;
    for (const auto& origin : entries_) {
      if (origin.first == prefix ||
          origin.first.compare(0, prefix.size() + 1, prefix + "|") == 0)
        total += origin.second.size();
    }
    return total;
  }

  void Invalidate() {
    std::lock_guard<std::mutex> lock(mutex_);
    for (auto& origin : entries_)
      for (auto& entry : origin.second) entry->usable.store(false);
    entries_.clear();
    cv_.notify_all();
  }

 private:
  static constexpr std::chrono::seconds kMaxIdle{60};
  static constexpr std::chrono::seconds kAcquireTimeout{30};
  static constexpr std::size_t kMaxPerOrigin = 4;
  static constexpr std::size_t kMaxGlobal = 64;

  // Pool mutex held; takes each entry's `mu` (pool -> entry order).
  void PruneLocked(
      std::vector<std::shared_ptr<PooledH2Connection>>& list) {
    const auto now = std::chrono::steady_clock::now();
    for (auto it = list.begin(); it != list.end();) {
      auto& entry = *it;
      std::lock_guard<std::mutex> entry_lock(entry->mu);
      const bool idle = entry->calls.empty() && entry->reserved == 0;
      const bool stale = idle && now - entry->idle_since >= kMaxIdle;
      if (!entry->usable.load() || stale) {
        entry->usable.store(false);
        it = list.erase(it);
      } else {
        ++it;
      }
    }
  }

  // Global cap pressure: drop idle legs of other origins before making callers
  // wait for a slot. Only entries with no in-flight stream are removed.
  void EvictIdleOtherOriginsLocked(const std::string& keep) {
    for (auto& origin : entries_) {
      if (origin.first == keep) continue;
      auto& list = origin.second;
      for (auto it = list.begin(); it != list.end();) {
        auto& entry = *it;
        std::lock_guard<std::mutex> entry_lock(entry->mu);
        if (entry->calls.empty() && entry->reserved == 0) {
          entry->usable.store(false);
          it = list.erase(it);
        } else {
          ++it;
        }
      }
    }
  }

  void ConsumeCreateLocked(const std::string& key) {
    auto found = pending_.find(key);
    if (found != pending_.end() && found->second > 0) {
      --found->second;
      if (found->second == 0) pending_.erase(found);
      if (pending_global_ > 0) --pending_global_;
    }
  }

  std::mutex mutex_;
  std::condition_variable cv_;
  std::map<std::string, std::vector<std::shared_ptr<PooledH2Connection>>>
      entries_;
  std::map<std::string, std::size_t> pending_;
  std::size_t pending_global_ = 0;
};

void PooledH2Connection::Release(
    const std::shared_ptr<H2StreamCall>& call) {
  bool dead = false;
  {
    std::lock_guard<std::mutex> lock(mu);
    if (call->id != 0) calls.erase(call->id);
    if (call->reserved_slot && reserved > 0) --reserved;
    call->reserved_slot = false;
    if (calls.empty() && reserved == 0)
      idle_since = std::chrono::steady_clock::now();
    dead = !usable.load();
  }
  changed.notify_all();
  if (owner != nullptr) owner->NotifyReleased(this, dead);
}

std::shared_ptr<UpstreamH2Pool> MakeUpstreamH2Pool() {
  return std::make_shared<UpstreamH2Pool>();
}

void ClearUpstreamH2Pool(UpstreamH2Pool* pool) {
  if (pool != nullptr) pool->Invalidate();
}

std::size_t UpstreamH2PoolRetained(UpstreamH2Pool* pool,
                                   const std::string& key) {
  return pool == nullptr ? 0 : pool->RetainedCount(key);
}

std::size_t UpstreamH2PoolRetainedForOrigin(UpstreamH2Pool* pool,
                                            const std::string& authority) {
  return pool == nullptr ? 0 : pool->RetainedForOrigin(authority);
}

namespace {
using http1::Header;
std::string Lower(std::string text) {
  std::transform(text.begin(), text.end(), text.begin(), [](unsigned char c) {
    return static_cast<char>(std::tolower(c));
  });
  return text;
}
std::string HeaderOf(const std::vector<Header>& headers,
                     const std::string& name) {
  auto values = http1::HeaderValues(headers, name);
  return values.empty() ? "" : values.front();
}
// HTTP/2 cleartext prior knowledge always opens with this fixed preface. The
// VPN tunnel only marks the payload as "not TLS", so the preface has to be
// recognised before the HTTP/1.1 parser turns "PRI * HTTP/2.0" into a request
// line and rewrites it upstream.
constexpr char kH2Preface[] = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
// Head() stops at the first empty line, i.e. the preface without its tail.
constexpr std::size_t kH2PrefaceHead = 18;
void Remove(std::vector<Header>* headers, const std::string& name) {
  headers->erase(std::remove_if(headers->begin(), headers->end(),
                                [&](const Header& h) {
                                  return Lower(h.name) == Lower(name);
                                }),
                 headers->end());
}
void Set(std::vector<Header>* headers, const std::string& name,
         const std::string& value) {
  Remove(headers, name);
  headers->push_back({name, value});
}
struct Url {
  std::string scheme, host, authority, path;
  uint16_t port = 0;
};
bool ParseUrl(const std::string& value, Url* out) {
  auto scheme = value.find("://");
  if (scheme == std::string::npos) return false;
  out->scheme = value.substr(0, scheme);
  auto end = value.find_first_of("/?#", scheme + 3);
  out->authority = value.substr(
      scheme + 3, end == std::string::npos ? end : end - scheme - 3);
  if (out->authority.find('@') != std::string::npos) return false;
  out->path = end == std::string::npos ? "/" : value.substr(end);
  if (!out->path.empty() && out->path[0] == '?') out->path.insert(0, "/");
  auto fragment = out->path.find('#');
  if (fragment != std::string::npos) out->path.resize(fragment);
  std::string port;
  if (!out->authority.empty() && out->authority[0] == '[') {
    auto close = out->authority.find(']');
    if (close == std::string::npos) return false;
    out->host = out->authority.substr(1, close - 1);
    if (close + 1 < out->authority.size()) {
      if (out->authority[close + 1] != ':') return false;
      port = out->authority.substr(close + 2);
    }
  } else {
    auto colon = out->authority.rfind(':');
    out->host = out->authority.substr(0, colon);
    if (colon != std::string::npos) port = out->authority.substr(colon + 1);
  }
  unsigned long numeric = out->scheme == "https" ? 443 : 80;
  if (!port.empty()) {
    try {
      std::size_t used;
      numeric = std::stoul(port, &used);
      if (used != port.size()) return false;
    } catch (...) {
      return false;
    }
  }
  if (out->host.empty() || numeric < 1 || numeric > 65535) return false;
  out->port = static_cast<uint16_t>(numeric);
  return true;
}
using Consumer = std::function<bool(const std::string&)>;
bool Body(net::Stream& stream, http1::BodyFraming framing,
          const Consumer& consume) {
  if (framing.kind == http1::BodyKind::kNone) return true;
  if (framing.kind == http1::BodyKind::kChunked) {
    std::string line, bytes;
    for (;;) {
      if (!stream.Line(&line)) return false;
      auto semi = line.find(';');
      auto length =
          line.substr(0, semi == std::string::npos ? line.size() - 2 : semi);
      uint64_t count;
      try {
        std::size_t used;
        count = std::stoull(length, &used, 16);
        if (used != length.size()) return false;
      } catch (...) {
        return false;
      }
      if (!count) {
        do {
          if (!stream.Line(&line)) return false;
        } while (line != "\r\n");
        return true;
      }
      while (count) {
        auto size = static_cast<std::size_t>(std::min<uint64_t>(count, 16384));
        if (!stream.Exact(size, &bytes) || !consume(bytes)) return false;
        count -= size;
      }
      if (!stream.Exact(2, &bytes) || bytes != "\r\n") return false;
    }
  }
  uint64_t left = framing.length;
  char buffer[16384];
  while (framing.kind == http1::BodyKind::kUntilClose || left) {
    auto count = framing.kind == http1::BodyKind::kUntilClose
                     ? sizeof(buffer)
                     : static_cast<std::size_t>(
                           std::min<uint64_t>(left, sizeof(buffer)));
    int n = stream.Read(buffer, count);
    if (n <= 0) return n == 0 && framing.kind == http1::BodyKind::kUntilClose;
    if (!consume(std::string(buffer, n))) return false;
    if (framing.kind != http1::BodyKind::kUntilClose) left -= n;
  }
  return true;
}
bool SendResponse(net::Stream& client, const interceptors::Exchange& e) {
  http1::ResponseHead head{"HTTP/1.1", e.status,
                           e.response_reason.empty() ? "OK" : e.response_reason,
                           e.response_headers};
  Remove(&head.headers, "Transfer-Encoding");
  Remove(&head.headers, kTrailerDroppedHeader);
  // A 1xx/204/205/304 answer never carries a payload (RFC 9110 6.4.1): even a
  // synthetic body is dropped and the head advertises zero length, so the
  // client never waits for bytes that cannot legally follow.
  const bool no_body = http1::StatusForbidsBody(e.status);
  Set(&head.headers, "Content-Length",
      std::to_string(no_body ? 0 : e.response_body.size()));
  return client.Write(http1::SerializeResponseHead(head)) &&
         (no_body || client.Write(e.response_body));
}

// A negotiated h2 connection that is not registered with the pool. Used when
// no pool is configured; it is never shared and is discarded after the
// exchange.
std::shared_ptr<PooledH2Connection> StandaloneH2(
    std::unique_ptr<net::Stream> stream) {
  auto entry = std::make_shared<PooledH2Connection>();
  entry->stream = std::move(stream);
  return entry;
}

// Retrying a request that the origin never answered is only harmless when the
// method can be repeated without side effects.
bool Idempotent(const std::string& method) {
  return method == "GET" || method == "HEAD" || method == "OPTIONS" ||
         method == "PUT" || method == "DELETE" || method == "TRACE";
}

// Performs at most one non-blocking read/demultiplex step. Only one thread
// reads at a time; the blocking wait for readability happens without `mu`,
// while H2Connection state and the per-stream queues are updated under it.
// Control frames are answered immediately, and DATA is credited at connection
// level here; the stream-level window update is sent by the owning exchange
// after it consumes the payload.
void PumpH2Events(const std::shared_ptr<PooledH2Connection>& pooled,
                  const std::shared_ptr<H2StreamCall>& call) {
  using namespace http2;
  std::unique_lock<std::mutex> lock(pooled->mu);
  if (!call->events.empty() || call->failed) return;
  if (pooled->reading) {
    pooled->changed.wait_for(lock, std::chrono::milliseconds(20));
    return;
  }
  pooled->reading = true;
  lock.unlock();

  char data[16384];
  int n = -1;
  bool attempted = false;
  std::string fatal_error;
  {
    // One SSL/BIO object serves both directions and its retry flags are
    // shared, so reads and writes are serialised on the I/O lock as well.
    std::lock_guard<std::mutex> io(pooled->io_mutex);
    if (pooled->stream->Ready(50)) {
      attempted = true;
      n = pooled->stream->Read(data, sizeof(data));
      if (n < 0 && !pooled->stream->LastReadRetryable())
        fatal_error = "upstream_h2_closed";
    }
  }

  std::vector<H2Event> events;
  std::string receive_error;
  // All H2Connection state, queue mutation and FailAllLocked below requires
  // `mu`, including the EOF path.
  lock.lock();
  if (attempted && n == 0) {
    fatal_error = "upstream_h2_closed";
  } else if (n > 0) {
    if (!pooled->connection.Receive(std::string(data, n), &events,
                                   &receive_error)) {
      fatal_error = receive_error.empty() ? "upstream_h2_protocol_error"
                                          : receive_error;
    }
  }

  std::string control_wire;
  for (const auto& event : events) {
    if (event.kind == H2EventKind::kSettings) {
      if (!event.ack) control_wire += pooled->connection.SendSettingsAck();
      if (!event.ack) {
        uint32_t advertised = 100;  // RFC 7540 initial default.
        for (const auto& setting : event.settings) {
          if (setting.id == 3) advertised = setting.value;
        }
        pooled->max_concurrent = std::max(
            1u, std::min<uint32_t>(advertised,
                                   PooledH2Connection::kMaxStreamsPerOrigin));
        pooled->settings_received = true;
      }
    } else if (event.kind == H2EventKind::kPing) {
      if (!event.ack) {
        Frame frame;
        frame.header.type = FrameType::kPing;
        frame.header.flags = kFlagAck;
        frame.payload = event.data;
        control_wire += SerializeFrame(frame);
      }
    } else if (event.kind == H2EventKind::kGoAway) {
      // RFC 7540 §6.8: streams above last_stream_id were not processed and
      // may be retried; at/below it must not be replayed blindly. The pool is
      // retired for new work either way.
      for (auto& item : pooled->calls) {
        if (item.first > event.stream_id) item.second->retry_safe = true;
        if (item.first <= event.stream_id) item.second->retry_safe = false;
      }
      fatal_error = "upstream_h2_goaway";
    } else if (event.kind == H2EventKind::kHeaders ||
               event.kind == H2EventKind::kData ||
               event.kind == H2EventKind::kRstStream) {
      auto found = pooled->calls.find(event.stream_id);
      if (found == pooled->calls.end()) {
        // Late frame for a stream whose exchange already timed out or was
        // cancelled. HPACK state has still been updated by Receive().
        continue;
      }
      auto& target = found->second;
      target->events.push_back(event);
      target->last_activity = std::chrono::steady_clock::now();
      if (event.kind == H2EventKind::kRstStream) {
        target->failed = true;
        target->error = "upstream_h2_reset";
      } else if (event.kind == H2EventKind::kData && !event.data.empty() &&
                 !event.end_stream) {
        control_wire +=
            pooled->connection.SendWindowUpdate(0, event.flow_control_bytes);
      }
    }
  }
  if (!fatal_error.empty()) pooled->FailAllLocked(fatal_error);
  pooled->reading = false;
  if (!control_wire.empty() && !pooled->WriteLocked(control_wire))
    pooled->FailAllLocked("upstream_h2_write_failed");
  // Release `mu` before taking the pool mutex: Acquire uses the opposite
  // order (pool -> connection).
  lock.unlock();
  pooled->changed.notify_all();
  if (pooled->owner != nullptr) pooled->owner->NotifyCapacity();
}

// Origin leg HTTP/2 for a single exchange. The caller has already negotiated
// ALPN h2. `call` is non-null when the pool reserved a stream slot in Acquire();
// otherwise it is registered here. Interceptors, capture and export still see
// one ordinary Exchange; only the wire framing differs. Multiple exchanges may
// run concurrently on the same connection, each with its own stream ID.
bool UpstreamH2(
    const std::shared_ptr<PooledH2Connection>& pooled,
    std::shared_ptr<H2StreamCall> call, const std::string& scheme,
    const std::string& authority, const std::string& path,
    const interceptors::Exchange& exchange, http1::ResponseHead* response,
    std::string* body, bool* streamed, bool* headers_seen,
    const std::function<bool(http1::ResponseHead*)>& stream_head,
    const std::function<bool(const std::string&)>& stream_bytes,
    std::string* error) {
  *streamed = false;
  *headers_seen = false;
  using namespace http2;

  struct CallGuard {
    std::shared_ptr<PooledH2Connection> connection;
    std::shared_ptr<H2StreamCall>* call;
    ~CallGuard() {
      if (*call != nullptr) {
        connection->Release(*call);
      }
    }
  } guard{pooled, &call};

  uint32_t stream_id = 0;
  {
    std::lock_guard<std::mutex> lock(pooled->mu);
    if (!pooled->usable.load()) {
      *error = "upstream_h2_closed";
      return false;
    }
    if (!pooled->initialized) {
      if (!pooled->WriteLocked(std::string(kH2Preface)) ||
          !pooled->WriteLocked(SerializeSettings({}, false))) {
        *error = "upstream_h2_preface_failed";
        pooled->FailAllLocked(*error);
        return false;
      }
      pooled->initialized = true;
    }
    if (call == nullptr) {
      call = std::make_shared<H2StreamCall>();
      call->last_activity = std::chrono::steady_clock::now();
    }
    // Assign and register the ID after the preface, under the same lock that
    // serialises HEADERS writes, so IDs reach the wire in strictly increasing
    // order.
    stream_id = pooled->next_stream_id;
    pooled->next_stream_id += 2;
    call->id = stream_id;
    if (call->reserved_slot) {
      call->reserved_slot = false;
      if (pooled->reserved > 0) --pooled->reserved;
    }
    pooled->calls[stream_id] = call;
    http1::RequestHead request;
    request.method = exchange.method;
    request.target = path;
    request.headers = exchange.request_headers;
    Remove(&request.headers, "Proxy-Connection");
    Remove(&request.headers, "Proxy-Authorization");
    Remove(&request.headers, "Transfer-Encoding");
    Remove(&request.headers, "Expect");
    const auto headers = FromH1Request(request, scheme, authority);
    if (!pooled->WriteLocked(pooled->connection.SendHeaders(
            stream_id, headers, exchange.request_body.empty()))) {
      *error = "upstream_h2_headers_failed";
      pooled->FailAllLocked(*error);
      return false;
    }
  }

  bool headers_done = false;
  bool done = false;
  std::size_t sent = 0;
  const auto started = std::chrono::steady_clock::now();
  const auto deadline = started + std::chrono::seconds(30);

  auto flush_body = [&]() -> bool {
    std::lock_guard<std::mutex> lock(pooled->mu);
    while (sent < exchange.request_body.size()) {
      const uint32_t window = pooled->connection.SendWindow(stream_id);
      if (window == 0) break;
      const auto count =
          std::min<std::size_t>(window, exchange.request_body.size() - sent);
      const std::string chunk = exchange.request_body.substr(sent, count);
      sent += count;
      const std::string wire = pooled->connection.SendData(
          stream_id, chunk, sent == exchange.request_body.size());
      if (wire.empty() || !pooled->WriteLocked(wire)) {
        *error = "upstream_h2_write_failed";
        pooled->FailAllLocked(*error);
        return false;
      }
    }
    return true;
  };

  if (!flush_body()) return false;
  while (!done) {
    const auto now = std::chrono::steady_clock::now();
    if (!*streamed && now >= deadline) {
      *error = "upstream_h2_timeout";
      return false;
    }
    {
      std::lock_guard<std::mutex> lock(pooled->mu);
      if (*streamed && now - call->last_activity >= std::chrono::seconds(60)) {
        *error = "upstream_h2_stream_idle_timeout";
        return false;
      }
    }
    if (exchange.cancelled && exchange.cancelled()) {
      std::lock_guard<std::mutex> lock(pooled->mu);
      pooled->WriteLocked(pooled->connection.SendRst(stream_id, 0x8));
      *error = "response_stream_cancelled";
      return false;
    }
    if (!flush_body()) return false;
    PumpH2Events(pooled, call);

    std::deque<H2Event> events;
    {
      std::lock_guard<std::mutex> lock(pooled->mu);
      events.swap(call->events);
      if (events.empty() && call->failed) {
        *error = call->error.empty() ? "upstream_h2_closed" : call->error;
        return false;
      }
    }
    for (const auto& event : events) {
      if (event.kind == H2EventKind::kRstStream) {
        *error = "upstream_h2_reset";
        return false;
      }
      if (event.kind == H2EventKind::kHeaders) {
        if (!headers_done) {
          http1::ResponseHead head;
          if (!FromH2Response(event.headers, &head, error)) return false;
          if (head.status == 101) {
            // HTTP/2 does not carry the HTTP/1.1 Upgrade handshake. Do not
            // pretend a 101 switched protocols on this origin leg.
            pooled->usable.store(false);
            *error = "upstream_h2_upgrade_not_supported";
            return false;
          }
          if (head.status >= 100 && head.status < 200) {
            if (event.end_stream) done = true;
            continue;
          }
          *headers_seen = true;
          const bool sse =
              Lower(HeaderOf(head.headers, "Content-Type"))
                  .find("text/event-stream") != std::string::npos;
          if (sse && stream_head && stream_bytes) {
            *response = head;
            if (!stream_head(response)) {
              std::lock_guard<std::mutex> lock(pooled->mu);
              pooled->WriteLocked(
                  pooled->connection.SendRst(stream_id, 0x8));
              *error = "response_stream_cancelled";
              return false;
            }
            *streamed = true;
          } else {
            *response = head;
          }
          headers_done = true;
        } else {
          // A second HEADERS block after the final response head is trailers.
          // HPACK state and END_STREAM still participate in the connection;
          // the fields themselves are not forwarded yet.
          ++call->trailers_dropped;
        }
        if (event.end_stream) done = true;
      } else if (event.kind == H2EventKind::kData) {
        if (!event.data.empty()) {
          if (*streamed) {
            if (!stream_bytes(event.data)) {
              std::lock_guard<std::mutex> lock(pooled->mu);
              pooled->WriteLocked(
                  pooled->connection.SendRst(stream_id, 0x8));
              *error = "response_stream_cancelled";
              return false;
            }
          } else {
            if (!AppendBoundedBody(body, event.data, error)) {
              std::lock_guard<std::mutex> lock(pooled->mu);
              pooled->WriteLocked(pooled->connection.SendRst(stream_id, 0x8));
              return false;
            }
          }
        }
        // Never grant credit for the final frame: the peer may already have
        // closed after END_STREAM and an extra write would look like failure.
        if (!event.data.empty() && !event.end_stream) {
          std::lock_guard<std::mutex> lock(pooled->mu);
          if (!pooled->WriteLocked(pooled->connection.SendWindowUpdate(
                  stream_id, event.flow_control_bytes))) {
            *error = "upstream_h2_window_failed";
            return false;
          }
        }
        if (event.end_stream) done = true;
      }
    }
  }
  if (!headers_done) {
    *error = "upstream_h2_missing_headers";
    return false;
  }
  if (exchange.method == "HEAD" || http1::StatusForbidsBody(response->status)) {
    body->clear();
  }
  if (call->trailers_dropped > 0) {
    Set(&response->headers, kTrailerDroppedHeader,
        std::to_string(call->trailers_dropped));
  }
  return true;
}
}  // namespace
ProtocolSession::ProtocolSession(interceptors::InterceptorChain* chain,
                                 ProtocolOptions options,
                                 ProtocolCapture capture,
                                 const std::atomic<bool>* running)
    : chain_(chain),
      options_(std::move(options)),
      capture_(std::move(capture)),
      running_(running) {}
std::unique_ptr<net::Stream> ProtocolSession::Connect(const std::string& host,
                                                      uint16_t port,
                                                      std::string* error) {
  return options_.connect ? options_.connect(host, port, error)
                          : net::Stream::Connect(host, port, error);
}
bool ProtocolSession::Handle(net::Stream& client, std::string* error) {
  std::string head;
  if (!client.Head(&head)) {
    *error = "request_head_incomplete";
    return false;
  }
  if (head == std::string(kH2Preface, kH2PrefaceHead)) {
    std::string tail;
    if (!client.Exact(6, &tail) || tail != "SM\r\n\r\n") return false;
    return H2(client, "http", error);
  }
  http1::RequestHead request;
  std::size_t used;
  if (http1::ParseRequestHead(head, &used, &request, error) !=
      http1::ParseStatus::kOk)
    return false;
  if (request.method != "CONNECT") {
    client.PutBack(head);
    return Http(client, "http", "", error);
  }
  Url target;
  if (!ParseUrl("https://" + request.target, &target)) {
    *error = "invalid_connect_target";
    return false;
  }
  if (!client.Write("HTTP/1.1 200 Connection Established\r\n\r\n"))
    return false;
  if (Lower(HeaderOf(request.headers, "X-Aquascope-Transport")) == "http") {
    // The tunnel marker only promises "not TLS". Cleartext HTTP/2 prior
    // knowledge starts with the connection preface, which must not reach the
    // HTTP/1.1 parser: it would emit a bogus PRI request upstream and the h2
    // client would abort with a protocol error.
    std::string plaintext_head;
    if (!client.Head(&plaintext_head)) {
      *error = "request_head_incomplete";
      return false;
    }
    if (plaintext_head == std::string(kH2Preface, kH2PrefaceHead)) {
      std::string tail;
      if (!client.Exact(6, &tail) || tail != "SM\r\n\r\n") return false;
      // h2c has no TLS layer to terminate and the upstream leg only speaks
      // HTTP/1.1, so the preface and all frames are relayed byte for byte.
      client.PutBack(plaintext_head + tail);
      return Tunnel(client, target.host, target.port, false, error);
    }
    client.PutBack(plaintext_head);
    return Http(client, "http", request.target, error);
  }
  bool decrypt = options_.enable_ssl && options_.authority &&
                 (!options_.decrypt_host || options_.decrypt_host(target.host));
  if (decrypt && options_.tls_passthrough &&
      options_.tls_passthrough(target.host))
    return Tunnel(client, target.host, target.port, false, error, std::string(),
                  "tls_passthrough_after_certificate_rejection");
  if (!decrypt) return Tunnel(client, target.host, target.port, false, error);
  std::string first;
  if (!client.Exact(1, &first)) return false;
  client.PutBack(first);
  if (static_cast<unsigned char>(first[0]) != 0x16)
    return Tunnel(client, target.host, target.port, false, error);
  if (!client.StartServerTls(options_.authority, target.host, options_.http2,
                             error)) {
    const std::string reason = *error;
    if (options_.tls_fallback) options_.tls_fallback(target.host, reason);
    // Fail open only when the client has not seen any of our handshake bytes:
    // then it is still waiting and its recorded ClientHello can be replayed to
    // the origin over a raw TCP leg. After a certificate rejection the client
    // already holds forged-handshake state, so the connection cannot continue
    // and only the remembered passthrough for later connections helps.
    if (client.WroteServerHandshakeBytes()) return false;
    const std::string prefix = client.TakeServerHandshakeBytes();
    client.DropTls();
    std::string tunnel_error;
    const bool ok = Tunnel(client, target.host, target.port, false,
                           &tunnel_error, prefix, reason);
    if (!ok) *error = tunnel_error.empty() ? reason : tunnel_error;
    return ok;
  }
  if (client.Protocol() == "h2") {
    std::string preface;
    if (!client.Exact(sizeof(kH2Preface) - 1, &preface) ||
        preface != kH2Preface) {
      *error = "invalid_h2_preface";
      return false;
    }
    return H2(client, "https", error);
  }
  if (!client.Exact(1, &first)) return false;
  client.PutBack(first);
  // A client that offered no ALPN (or ignored our selection) can still switch
  // to HTTP/2 with the plaintext preface inside the tunnel. Detect it before
  // the HTTP/1.1 parser turns "PRI * HTTP/2.0" into a bogus PRI request.
  if (std::toupper(static_cast<unsigned char>(first[0])) == 'P') {
    std::string line;
    if (client.Head(&line)) {
      if (line == std::string(kH2Preface, kH2PrefaceHead)) {
        std::string tail;
        if (!client.Exact(6, &tail) || tail != "SM\r\n\r\n") {
          *error = "invalid_h2_preface";
          return false;
        }
        return H2(client, "https", error);
      }
      client.PutBack(line);
    }
  }
  if (!std::isalpha(static_cast<unsigned char>(first[0])))
    return Tunnel(client, target.host, target.port, true, error);
  return Http(client, "https", request.target, error);
}
bool ProtocolSession::Http(net::Stream& client, const std::string& scheme,
                           const std::string& authority, std::string* error) {
  while (!running_ || running_->load()) {
    std::string head, body;
    if (!client.Head(&head)) return true;
    http1::RequestHead request;
    std::size_t used;
    if (http1::ParseRequestHead(head, &used, &request, error) !=
        http1::ParseStatus::kOk)
      return false;
    if (!authority.empty() && !http1::HasHeader(request.headers, "Host"))
      request.headers.push_back({"Host", authority});
    // Header phase: Surge rule rejection and header-only request scripts run
    // before the body is buffered, so an upload can be answered without being
    // read. Framing is fixed from the original head; a script may not change
    // how many bytes the client is about to send.
    const auto framing = http1::FramingFromHeaders(request.headers, false);
    const std::string original_host = HeaderOf(request.headers, "Host");
    const std::string base_url =
        request.target.find("://") != std::string::npos
            ? request.target
            : scheme + "://" + original_host + request.target;
    interceptors::Exchange head_exchange;
    head_exchange.protocol =
        request.version == "HTTP/2" ? "HTTP/2" : "HTTP/1.1";
    head_exchange.epoch = options_.epoch;
    head_exchange.method = request.method;
    head_exchange.url = base_url;
    head_exchange.connect_url = base_url;
    head_exchange.request_headers = request.headers;
    if (running_ != nullptr) {
      head_exchange.cancelled = [running = running_] {
        return !running->load();
      };
    }
    const auto head_chain = chain_->Freeze();
    const bool head_short =
        head_chain->Run(interceptors::Hook::kOnRequestHead, &head_exchange) ==
            interceptors::ChainResult::kShortCircuit ||
        head_exchange.blocked_request || head_exchange.synthetic_response;
    if (head_short) {
      head_exchange.request_id =
          capture_.next_id ? capture_.next_id() : 1;
      if (head_exchange.status == 0) {
        head_exchange.status =
            head_exchange.blocked_request && !head_exchange.synthetic_response
                ? 403
                : 200;
      }
      if (head_exchange.blocked_request && !head_exchange.synthetic_response)
        head_exchange.response_reason = "Blocked";
      if (head_exchange.synthetic_response)
        head_chain->Run(interceptors::Hook::kOnResponse, &head_exchange);
      if (capture_.begin) capture_.begin(head_exchange);
      if (capture_.complete) capture_.complete(head_exchange);
      if (!SendResponse(client, head_exchange)) return false;
      // The client body was never read; the connection cannot be reused.
      return true;
    }
    request.headers = head_exchange.request_headers;
    if (!head_exchange.method.empty()) request.method = head_exchange.method;
    if (!http1::HasHeader(request.headers, "Host") && !original_host.empty())
      request.headers.push_back({"Host", original_host});
    const std::string url_override =
        head_exchange.url == base_url ? std::string() : head_exchange.url;
    // A header-phase script may replace the request body. The client's bytes
    // still have to be drained (otherwise the next request on a kept-alive
    // connection would be parsed out of them), but only the replacement is
    // forwarded, and Content-Length is derived from it downstream.
    const bool body_replaced = head_exchange.request_body_replaced;
    const std::string replacement_body = head_exchange.request_body;
    if (Lower(HeaderOf(request.headers, "Expect")) == "100-continue" &&
        !client.Write("HTTP/1.1 100 Continue\r\n\r\n"))
      return false;
    if (!Body(client, framing,
              [&](const std::string& bytes) {
                if (body_replaced) return true;
                return AppendBoundedBody(&body, bytes, error, true);
              })) {
      if (error->empty()) *error = "request_body_incomplete";
      return false;
    }
    if (body_replaced) body = replacement_body;
    interceptors::Exchange exchange;
    bool ok =
        Exchange(&client, request, std::move(body), scheme, &exchange, error,
                 [&client](const interceptors::Exchange& e) {
                   http1::ResponseHead head{"HTTP/1.1", e.status,
                                            e.response_reason,
                                            e.response_headers};
                   Remove(&head.headers, "Content-Length");
                   Remove(&head.headers, "Transfer-Encoding");
                   Set(&head.headers, "Transfer-Encoding", "chunked");
                   return client.Write(http1::SerializeResponseHead(head));
                 },
                 [&client](const std::string& bytes) {
                   std::ostringstream size;
                   size << std::hex << bytes.size();
                   return client.Write(size.str() + "\r\n" + bytes + "\r\n");
                 },
                 url_override, true);
    if (!ok) {
      if (!exchange.response_started) {
        exchange.status = 502;
        exchange.response_reason = "Bad Gateway";
        exchange.response_body = *error;
        SendResponse(client, exchange);
      }
      return false;
    }
    if (exchange.status == 101 ||
        Lower(HeaderOf(request.headers, "Connection")) == "close" ||
        Lower(HeaderOf(exchange.response_headers, "Connection")) == "close")
      return true;
    // A streaming response uses chunked framing; Exchange has already written
    // the terminal chunk. Do not parse the next request from leftover bytes on
    // a connection whose close semantics are controlled by the upstream path.
    if (exchange.response_started) return true;
  }
  return true;
}
bool ProtocolSession::Exchange(
    net::Stream* client, http1::RequestHead request, std::string body,
    const std::string& scheme, interceptors::Exchange* e, std::string* error,
    std::function<bool(const interceptors::Exchange&)> stream_head,
    std::function<bool(const std::string&)> stream_bytes,
    const std::string& url_override, bool request_head_intercepted) {
  auto chain = chain_->Freeze();
  if (running_ != nullptr) {
    e->cancelled = [running = running_] { return !running->load(); };
  }
  e->protocol = request.version == "HTTP/2" ? "HTTP/2" : "HTTP/1.1";
  e->request_id = capture_.next_id ? capture_.next_id() : 1;
  e->epoch = options_.epoch;
  e->method = request.method;
  e->url =
      request.target.find("://") != std::string::npos
          ? request.target
          : scheme + "://" + HeaderOf(request.headers, "Host") + request.target;
  if (!url_override.empty()) e->url = url_override;
  e->connect_url = e->url;
  e->request_headers = request.headers;
  e->request_body = std::move(body);
  e->request_head_intercepted = request_head_intercepted;
  chain->Run(interceptors::Hook::kPreConnect, e);
  if (capture_.begin) capture_.begin(*e);
  bool completed = false;
  struct CompleteOnError {
    std::function<void()> run;
    ~CompleteOnError() { run(); }
  } finalizer{[&] {
    struct End {
      std::function<void()> run;
      ~End() { run(); }
    } end{[&] {
      if (capture_.end) capture_.end(e->request_id);
    }};
    if (completed) return;
    if (e->status == 0) {
      e->status = 502;
      e->response_reason = "Bad Gateway";
      e->response_body = *error;
    }
    e->error = *error;
    chain->Run(interceptors::Hook::kOnError, e);
    if (capture_.complete) capture_.complete(*e);
  }};
  const auto original_url = e->url;
  bool blocked = chain->Run(interceptors::Hook::kOnRequest, e) ==
                     interceptors::ChainResult::kShortCircuit ||
                 e->blocked_request;
  if (running_ && !running_->load()) {
    *error = "runtime_stopped";
    return false;
  }
  if (e->connect_url == original_url) e->connect_url = e->url;
  Remove(&e->request_headers, "Transfer-Encoding");
  if (!e->request_body.empty() ||
      http1::HasHeader(e->request_headers, "Content-Length"))
    Set(&e->request_headers, "Content-Length",
        std::to_string(e->request_body.size()));
  bool synthetic = !blocked && (chain->Run(interceptors::Hook::kExecute, e) ==
                                    interceptors::ChainResult::kShortCircuit ||
                                e->synthetic_response);
  if (blocked) {
    e->status = 403;
    e->response_reason = "Blocked";
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    return !client || SendResponse(*client, *e);
  }
  if (synthetic) {
    if (!e->status) e->status = 200;
    chain->Run(interceptors::Hook::kOnResponse, e);
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    return !client || SendResponse(*client, *e);
  }
  Url url, endpoint;
  if (!ParseUrl(e->url, &url) ||
      !ParseUrl(e->connect_url.empty() ? e->url : e->connect_url, &endpoint)) {
    *error = "invalid_upstream_url";
    return false;
  }
  tls::ClientCertificate certificate;
  std::string client_cert_error;
  const bool matched = options_.client_certificates &&
                       options_.client_certificates->Match(
                           url.host, &certificate, &client_cert_error);
  // The key separates both origins and the two client certificate policies: a
  // connection opened with a certificate must never be handed to a host that
  // matched nothing.
  // Only TLS origins can select h2 through ALPN, so cleartext requests never
  // touch the pool.
  UpstreamH2Pool* pool =
      url.scheme == "https" ? options_.h2_pool.get() : nullptr;
  const std::string pool_key =
      url.scheme + "://" + url.authority + (matched ? "|client-cert" : "");
  std::unique_ptr<net::Stream> upstream;
  auto connect_upstream = [&]() -> bool {
    upstream = Connect(endpoint.host, endpoint.port, error);
    if (!upstream) return false;
    if (url.scheme == "https" &&
        !upstream->StartClientTls(url.host, options_.upstream_ca_pem, error,
                                  options_.http2, options_.upstream_ca_directory,
                                  matched ? &certificate : nullptr))
      return false;
    ++e->upstream_connections;
    return true;
  };
  bool reused = false;
  bool create_reserved = false;
  std::shared_ptr<PooledH2Connection> pooled;
  std::shared_ptr<H2StreamCall> call;
  if (pool != nullptr) {
    const H2AcquireStatus status =
        pool->Acquire(pool_key, &pooled, &call, error);
    if (status == H2AcquireStatus::kExhausted) return false;
    reused = status == H2AcquireStatus::kReused;
    create_reserved = status == H2AcquireStatus::kCreate;
  }
  if (pooled == nullptr) {
    if (!connect_upstream()) {
      if (create_reserved) pool->CancelCreate(pool_key);
      return false;
    }
    if (url.scheme == "https" && upstream->Protocol() == "h2") {
      pooled = pool != nullptr
                    ? pool->Adopt(pool_key, std::move(upstream), create_reserved)
                    : StandaloneH2(std::move(upstream));
      create_reserved = false;
    } else if (create_reserved) {
      pool->CancelCreate(pool_key);
      create_reserved = false;
    }
  }
  if (pooled != nullptr) {
    http1::ResponseHead response;
    std::string body;
    bool streamed = false;
    // Response interceptors must see the final head before it is forwarded.
    // UpstreamH2 pauses at the first HEAD until this callback returns.
    bool response_intercepted = false;
    streams::SseParser sse_parser;
    auto prepare_stream_head = [&](http1::ResponseHead* head) {
      if (!response_intercepted) {
        e->status = head->status;
        e->response_reason = head->reason;
        e->response_headers = head->headers;
        chain->Run(interceptors::Hook::kOnResponse, e);
        response_intercepted = true;
        if (e->blocked_response) return false;
        e->response_started = true;
        head->status = e->status;
        head->reason = e->response_reason;
        head->headers = e->response_headers;
        Remove(&head->headers, kTrailerDroppedHeader);
      }
      if (stream_head && !stream_head(*e)) return false;
      return true;
    };
    auto stream_h2_bytes = [&](const std::string& bytes) {
      if (capture_.bytes) capture_.bytes(e->request_id, 1, bytes);
      std::vector<streams::SseEvent> events;
      if (!sse_parser.Feed(bytes, &events, error)) return false;
      for (const auto& event : events) {
        if (capture_.frame)
          capture_.frame(e->request_id, 1, event.data, 1);
      }
      if (stream_bytes && !stream_bytes(bytes)) return false;
      return true;
    };
    bool headers_seen = false;
    bool ok = false;
    for (int attempt = 0; attempt < 2 && !ok; ++attempt) {
      ok = UpstreamH2(pooled, call, url.scheme, url.authority, url.path, *e,
                      &response, &body, &streamed, &headers_seen,
                      prepare_stream_head, stream_h2_bytes, error);
      if (ok) break;
      // An idle pooled connection can be closed by the origin without notice.
      // Only a failure on a reused leg, before any response head arrived, on a
      // method that is safe to send twice, is retried on a fresh connection.
      const bool retry = reused && attempt == 0 && !headers_seen &&
                         !e->response_started && call->retry_safe &&
                         Idempotent(e->method);
      if (!retry) break;
      body.clear();
      // UpstreamH2's guard released the failed stream on return, but keeps
      // `call` set so diagnostics can see its ID. Drop it before acquiring a
      // new slot; assigning a new shared_ptr below replaces it safely.
      call.reset();
      // The failed leg may still be marked usable (for example a response
      // timeout); never hand the same questionable connection to the retry.
      if (pool != nullptr) pool->Retire(pooled);
      if (pool != nullptr) {
        const H2AcquireStatus status =
            pool->Acquire(pool_key, &pooled, &call, error);
        if (status == H2AcquireStatus::kExhausted) return false;
        create_reserved = status == H2AcquireStatus::kCreate;
        if (pooled != nullptr) {
          reused = true;
          continue;
        }
      }
      if (!connect_upstream()) {
        if (create_reserved) pool->CancelCreate(pool_key);
        return false;
      }
      if (upstream->Protocol() != "h2") {
        if (create_reserved) pool->CancelCreate(pool_key);
        *error = "upstream_h2_downgraded";
        return false;
      }
      pooled = pool != nullptr
                    ? pool->Adopt(pool_key, std::move(upstream), create_reserved)
                    : StandaloneH2(std::move(upstream));
      create_reserved = false;
      reused = false;
    }
    if (!ok) {
      if (e->blocked_response && !e->response_started) {
        e->status = 403;
        e->response_reason = "Blocked";
        e->response_body.clear();
        completed = true;
        if (capture_.complete) capture_.complete(*e);
        return !client || SendResponse(*client, *e);
      }
      return false;
    }
    e->status = response.status;
    e->response_reason = response.reason;
    e->response_headers = response.headers;
    e->response_body = std::move(body);
    if (!response_intercepted)
      chain->Run(interceptors::Hook::kOnResponse, e);
    if (e->blocked_response) {
      e->status = 403;
      e->response_reason = "Blocked";
      e->response_body.clear();
    }
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    if (streamed) {
      // The response head and DATA chunks have already crossed the client
      // stream. HTTP/1.1 uses chunked framing; h2 has its own END_STREAM flag
      // and receives no HTTP/1.1 terminator here.
      if (client && !client->Write("0\r\n\r\n")) return false;
      return true;
    }
    return !client || SendResponse(*client, *e);
  }
  request.method = e->method;
  request.target = url.path;
  // The upstream leg is always HTTP/1.1, whatever the client spoke. Keeping a
  // client "HTTP/2" version here writes an invalid request line
  // ("GET /x HTTP/2") that real origins answer with 400.
  request.version = "HTTP/1.1";
  request.headers = e->request_headers;
  Remove(&request.headers, "Proxy-Connection");
  Remove(&request.headers, "Proxy-Authorization");
  Remove(&request.headers, "Transfer-Encoding");
  Remove(&request.headers, "Expect");
  Set(&request.headers, "Host", url.authority);
  if (!e->request_body.empty() ||
      http1::HasHeader(request.headers, "Content-Length"))
    Set(&request.headers, "Content-Length",
        std::to_string(e->request_body.size()));
  http1::ResponseHead response;
  std::string head;
  std::size_t used;
  // A fresh upstream can die between connect and the first response byte: the
  // origin may reset the connection, or the TLS peer may close during the
  // handshake. Nothing has been observed by the client yet at this point, so a
  // single reconnect is safe for idempotent methods and prevents a spurious
  // 502. Non-idempotent requests are never replayed because the origin may
  // already have applied them.
  const bool may_retry = (call == nullptr || call->retry_safe) &&
                         Idempotent(e->method);
  for (int attempt = 0;; ++attempt) {
    const std::string head_wire = http1::SerializeRequestHead(request);
    if (!upstream->Write(head_wire) || !upstream->Write(e->request_body)) {
      *error = "upstream_write_failed";
      if (!may_retry || attempt != 0) return false;
    } else {
      bool head_ok = false;
      bool retryable = false;
      do {
        if (!upstream->Head(&head)) {
          // A closed or reset peer is worth one reconnect; a partial head that
          // parsed as malformed is not, because the origin is reachable and
          // answering.
          retryable = true;
          break;
        }
        if (http1::ParseResponseHead(head, &used, &response, error) !=
            http1::ParseStatus::kOk) {
          *error = "response_head_incomplete";
          break;
        }
        head_ok = true;
      } while (response.status >= 100 && response.status < 200 &&
               response.status != 101);
      if (head_ok) break;
      if (!may_retry || attempt != 0 || !retryable) return false;
    }
    upstream.reset();
    if (!connect_upstream()) return false;
  }
  e->status = response.status;
  e->response_reason = response.reason;
  e->response_headers = response.headers;
  bool streaming = Lower(HeaderOf(response.headers, "Content-Type"))
                       .find("text/event-stream") != std::string::npos;
  if (response.status == 101) {
    chain->Run(interceptors::Hook::kOnResponse, e);
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    if (!client) {
      *error = "h2_upgrade_requires_extended_connect";
      return false;
    }
    response.headers = e->response_headers;
    e->response_started = true;
    if (!client->Write(http1::SerializeResponseHead(response))) return false;
    return Pump(*client, *upstream, e->request_id, "websocket", error);
  }
  auto framing = http1::FramingFromHeaders(response.headers, true);
  if (e->method == "HEAD" || http1::StatusForbidsBody(e->status))
    framing.kind = http1::BodyKind::kNone;
  if (streaming && (client || stream_bytes)) {
    chain->Run(interceptors::Hook::kOnResponse, e);
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    response.status = e->status;
    response.headers = e->response_headers;
    Remove(&response.headers, kTrailerDroppedHeader);
    Remove(&response.headers, "Content-Length");
    Set(&response.headers, "Transfer-Encoding", "chunked");
    e->response_started = true;
    if (client ? !client->Write(http1::SerializeResponseHead(response))
               : !stream_head(*e))
      return false;
    streams::SseParser parser;
    bool ok = Body(*upstream, framing, [&](const std::string& bytes) {
      if (capture_.bytes) capture_.bytes(e->request_id, 1, bytes);
      std::vector<streams::SseEvent> events;
      if (!parser.Feed(bytes, &events, error)) return false;
      for (const auto& event : events)
        if (capture_.frame) capture_.frame(e->request_id, 1, event.data, 1);
      if (stream_bytes) return stream_bytes(bytes);
      std::ostringstream size;
      size << std::hex << bytes.size();
      return client->Write(size.str() + "\r\n" + bytes + "\r\n");
    });
    if (ok && client) client->Write("0\r\n\r\n");
    return ok;
  }
  if (!Body(*upstream, framing, [&](const std::string& bytes) {
        return AppendBoundedBody(&e->response_body, bytes, error);
      })) {
    if (error->empty()) *error = "response_body_incomplete";
    return false;
  }
  chain->Run(interceptors::Hook::kOnResponse, e);
  if (e->blocked_response) {
    e->status = 403;
    e->response_reason = "Blocked";
    e->response_body.clear();
  }
  completed = true;
  if (capture_.complete) capture_.complete(*e);
  return !client || SendResponse(*client, *e);
}
bool ProtocolSession::Tunnel(net::Stream& client, const std::string& host,
                             uint16_t port, bool tls_upstream,
                             std::string* error, const std::string& prefix,
                             const std::string& degraded) {
  auto upstream = Connect(host, port, error);
  if (!upstream) return false;
  if (tls_upstream &&
      !upstream->StartClientTls(host, options_.upstream_ca_pem, error, false,
                                options_.upstream_ca_directory))
    return false;
  interceptors::Exchange e;
  e.request_id = capture_.next_id ? capture_.next_id() : 1;
  e.method = "CONNECT";
  e.protocol = degraded.empty() ? (tls_upstream ? "TLS tunnel" : "TCP tunnel")
                                : "TLS tunnel (passthrough)";
  e.url =
      (tls_upstream ? "tls://" : "tcp://") + host + ":" + std::to_string(port);
  e.status = 200;
  if (!degraded.empty()) e.response_reason = degraded;
  if (capture_.begin) capture_.begin(e);
  if (capture_.complete) capture_.complete(e);
  if (!prefix.empty() && !upstream->Write(prefix)) {
    *error = "upstream_write_failed";
    return false;
  }
  auto ok = Pump(client, *upstream, e.request_id, "mqtt", error);
  if (capture_.end) capture_.end(e.request_id);
  return ok;
}
bool ProtocolSession::Pump(net::Stream& client, net::Stream& upstream,
                           uint64_t id, const std::string& kind,
                           std::string* error) {
  streams::WsParser ws[2];
  ws[1].SetClientMode(true);
  streams::MqttParser mqtt[2];
  char data[16384];
  while (!running_ || running_->load()) {
    for (unsigned side = 0; side < 2; ++side) {
      auto& from = side ? upstream : client;
      auto& to = side ? client : upstream;
      if (!from.Ready(20)) continue;
      int n = from.Read(data, sizeof(data));
      if (n <= 0) return n == 0;
      std::string bytes(data, n);
      if (!to.Write(bytes)) {
        *error = "stream_write_failed";
        return false;
      }
      if (capture_.bytes) capture_.bytes(id, side, bytes);
      if (kind == "websocket") {
        std::vector<streams::WsFrame> frames;
        if (ws[side].Feed(bytes, &frames, error) ==
            streams::WsParseStatus::kInvalid)
          return false;
        for (const auto& frame : frames)
          if (capture_.frame)
            capture_.frame(id, side, frame.payload,
                           static_cast<uint32_t>(frame.opcode));
      } else {
        std::vector<streams::MqttPacket> packets;
        if (mqtt[side].Feed(bytes, &packets, error) ==
            streams::MqttParseStatus::kInvalid)
          continue;
        for (const auto& packet : packets)
          if (capture_.frame)
            capture_.frame(id, side, packet.payload,
                           static_cast<uint32_t>(packet.type));
      }
    }
  }
  return true;
}

bool ProtocolSession::H2(net::Stream& client, const std::string& scheme,
                         std::string* error) {
  using namespace http2;
  H2Connection connection(true);
  if (!client.Write(SerializeSettings({}, false))) return false;
  struct Pipe {
    std::mutex mutex;
    std::condition_variable changed;
    std::deque<std::string> chunks;
    std::size_t bytes = 0;
    interceptors::Exchange head;
    bool headers = false, streaming = false, done = false, cancelled = false;
  };
  struct Pending {
    http1::RequestHead request;
    std::string body;
    std::future<void> work;
    std::shared_ptr<Pipe> pipe = std::make_shared<Pipe>();
    bool started = false, headers = false;
    bool head_intercepted = false, body_replaced = false;
    std::string head_url;
    // Set when the header phase answered the stream before its body arrived.
    // Remaining DATA is discarded but still credited, so the client is never
    // wedged on flow control.
    bool head_answered = false;
    std::string output;
    std::size_t sent = 0;
    // The response head already closed the stream (no payload is legal), so
    // the drain path must not append an empty DATA frame.
    bool ended = false;
  };
  std::map<uint32_t, Pending> pending;
  auto cancel = [](const std::shared_ptr<Pipe>& pipe) {
    {
      std::lock_guard<std::mutex> lock(pipe->mutex);
      pipe->cancelled = true;
    }
    pipe->changed.notify_all();
  };
  struct CancelAll {
    std::function<void()> run;
    ~CancelAll() { run(); }
  } cleanup{[&] {
    for (auto& item : pending) cancel(item.second.pipe);
  }};
  auto start = [&](uint32_t id) {
    auto& p = pending[id];
    if (p.started) return;
    p.started = true;
    auto request = p.request;
    auto body = std::move(p.body);
    auto pipe = p.pipe;
    const bool head_intercepted = p.head_intercepted;
    const std::string head_url = p.head_url;
    const std::string exchange_scheme = scheme;
    p.work =
        std::async(std::launch::async,
                   [this, request, body = std::move(body), pipe,
                    exchange_scheme, head_intercepted,
                    head_url]() mutable {
                     interceptors::Exchange e;
                     std::string why;
                     auto head = [pipe](const interceptors::Exchange& e) {
                       std::lock_guard<std::mutex> lock(pipe->mutex);
                       if (pipe->cancelled) return false;
                       pipe->head = e;
                       pipe->headers = true;
                       pipe->streaming = true;
                       return true;
                     };
                     auto bytes = [pipe](const std::string& data) {
                       std::unique_lock<std::mutex> lock(pipe->mutex);
                       pipe->changed.wait(lock, [&] {
                         return pipe->cancelled || pipe->bytes < 1024u * 1024u;
                       });
                       if (pipe->cancelled) return false;
                       pipe->chunks.push_back(data);
                       pipe->bytes += data.size();
                       return true;
                     };
                     bool ok = Exchange(nullptr, request, std::move(body),
                                        exchange_scheme, &e, &why, head,
                                        bytes, head_url, head_intercepted);
                     std::lock_guard<std::mutex> lock(pipe->mutex);
                     if (!pipe->headers) {
                       if (!ok) {
                         e.status = 502;
                         e.response_reason = "Bad Gateway";
                         e.response_body = why;
                       }
                       pipe->head = e;
                       pipe->headers = true;
                       if (!e.response_body.empty()) {
                         pipe->bytes = e.response_body.size();
                         pipe->chunks.push_back(std::move(e.response_body));
                       }
                     }
                     pipe->done = true;
                   });
  };
  // A client GOAWAY ends the connection for new streams but must not abandon
  // responses already in flight. Drain them for a bounded grace period, then
  // close; the previous loop exited immediately and truncated every active
  // response when a browser reused a connection being torn down.
  bool goaway_received = false;
  auto drain_deadline = std::chrono::steady_clock::time_point::max();
  while (!running_ || running_->load()) {
    if (connection.goaway()) {
      if (pending.empty()) break;
      const auto now = std::chrono::steady_clock::now();
      if (drain_deadline == std::chrono::steady_clock::time_point::max())
        drain_deadline = now + std::chrono::seconds(5);
      if (now >= drain_deadline) break;
    }
    for (auto it = pending.begin(); it != pending.end();) {
      auto& p = it->second;
      bool erase = false;
      {
        std::lock_guard<std::mutex> lock(p.pipe->mutex);
        if (!p.headers && p.pipe->headers) {
          auto& e = p.pipe->head;
          // A status that forbids a payload is answered on the head frame:
          // any synthetic body is dropped and the stream ends there, so the
          // client never receives a DATA frame it would have to ignore.
          const bool no_body =
              p.request.method == "HEAD" || http1::StatusForbidsBody(e.status);
          if (no_body) {
            p.pipe->chunks.clear();
            p.pipe->bytes = 0;
          }
          http1::ResponseHead head{"HTTP/2", e.status, e.response_reason,
                                   e.response_headers};
          Remove(&head.headers, kTrailerDroppedHeader);
          Remove(&head.headers, "Transfer-Encoding");
          if (p.pipe->streaming)
            Remove(&head.headers, "Content-Length");
          else
            Set(&head.headers, "Content-Length", std::to_string(p.pipe->bytes));
          if (!client.Write(connection.SendHeaders(
                  it->first, FromH1Response(head), no_body)))
            return false;
          p.headers = true;
          p.ended = no_body;
        }
        if (p.headers && p.output.empty() && !p.pipe->chunks.empty()) {
          p.output = std::move(p.pipe->chunks.front());
          p.pipe->chunks.pop_front();
          p.pipe->bytes -= p.output.size();
          p.sent = 0;
          p.pipe->changed.notify_all();
        }
        erase = p.headers && p.pipe->done && p.pipe->chunks.empty() &&
                p.output.empty();
      }
      while (p.sent < p.output.size() && connection.SendWindow(it->first)) {
        auto count = std::min<std::size_t>({16384, p.output.size() - p.sent,
                                            connection.SendWindow(it->first)});
        auto wire = connection.SendData(it->first,
                                        p.output.substr(p.sent, count), false);
        if (wire.empty() || !client.Write(wire)) return false;
        p.sent += count;
      }
      if (p.sent == p.output.size()) p.output.clear();
      if (erase) {
        if (!p.ended &&
            !client.Write(connection.SendData(it->first, "", true)))
          return false;
        it = pending.erase(it);
      } else
        ++it;
    }
    if (!client.Ready(25)) continue;
    char bytes[16384];
    int n = client.Read(bytes, sizeof(bytes));
    if (n <= 0) return n == 0;
    std::vector<H2Event> events;
    if (!connection.Receive(std::string(bytes, n), &events, error))
      return false;
    for (const auto& event : events) {
      if (event.kind == H2EventKind::kSettings && !event.ack) {
        if (!client.Write(connection.SendSettingsAck())) return false;
      } else if (event.kind == H2EventKind::kPing && !event.ack) {
        Frame frame;
        frame.header.type = FrameType::kPing;
        frame.header.flags = kFlagAck;
        frame.payload = event.data;
        if (!client.Write(SerializeFrame(frame))) return false;
      } else if (event.kind == H2EventKind::kHeaders) {
        if (pending.size() >= 200) {
          client.Write(connection.SendRst(event.stream_id, 7));
          continue;
        }
        auto& p = pending[event.stream_id];
        if (p.started) {
          *error = "duplicate_h2_headers";
          return false;
        }
        if (!FromH2Request(event.headers, &p.request, error)) return false;
        // Header phase for HTTP/2: Surge rejection and requires-body=false
        // request scripts decide from the HEADERS frame alone, so an upload can
        // be refused before any DATA is accepted. The response is queued in the
        // pipe and written by the normal response pump below.
        {
          interceptors::Exchange head_exchange;
          head_exchange.protocol = "HTTP/2";
          head_exchange.epoch = options_.epoch;
          head_exchange.method = p.request.method;
          head_exchange.url = scheme + "://" + HeaderOf(p.request.headers, "Host") +
                              p.request.target;
          head_exchange.connect_url = head_exchange.url;
          head_exchange.request_headers = p.request.headers;
          if (running_ != nullptr) {
            head_exchange.cancelled = [running = running_] {
              return !running->load();
            };
          }
          const auto head_chain = chain_->Freeze();
          const bool head_short =
              head_chain->Run(interceptors::Hook::kOnRequestHead,
                              &head_exchange) ==
                  interceptors::ChainResult::kShortCircuit ||
              head_exchange.blocked_request || head_exchange.synthetic_response;
          if (head_short) {
            if (head_exchange.status == 0) {
              head_exchange.status =
                  head_exchange.blocked_request &&
                          !head_exchange.synthetic_response
                      ? 403
                      : 200;
            }
            if (head_exchange.blocked_request &&
                !head_exchange.synthetic_response)
              head_exchange.response_reason = "Blocked";
            if (head_exchange.synthetic_response)
              head_chain->Run(interceptors::Hook::kOnResponse, &head_exchange);
            head_exchange.request_id =
                capture_.next_id ? capture_.next_id() : 1;
            if (capture_.begin) capture_.begin(head_exchange);
            if (capture_.complete) capture_.complete(head_exchange);
            std::lock_guard<std::mutex> lock(p.pipe->mutex);
            p.pipe->head = head_exchange;
            p.pipe->headers = true;
            p.pipe->bytes = head_exchange.response_body.size();
            if (!head_exchange.response_body.empty())
              p.pipe->chunks.push_back(head_exchange.response_body);
            p.pipe->done = true;
            p.head_answered = true;
            p.started = true;
            continue;
          }
          // Header-only changes (method/url/headers/body replacement) flow into
          // the buffered exchange exactly like the HTTP/1.1 path.
          p.request.method = head_exchange.method;
          p.request.headers = head_exchange.request_headers;
          if (!head_exchange.url.empty()) p.head_url = head_exchange.url;
          if (head_exchange.request_body_replaced) {
            p.body = head_exchange.request_body;
            p.body_replaced = true;
          }
          p.head_intercepted = true;
        }
        if (event.end_stream) start(event.stream_id);
      } else if (event.kind == H2EventKind::kData) {
        auto it = pending.find(event.stream_id);
        if (it == pending.end()) {
          client.Write(connection.SendRst(event.stream_id, 5));
          // The stream is already gone, but DATA still spends connection-level
          // flow-control credit (RFC 9113 §6.9). Without this update the
          // budget leaks every time a client keeps uploading into a stream the
          // proxy answered or rejected early, and the connection eventually
          // stalls for every stream on it.
          if (!event.data.empty())
            client.Write(
                connection.SendWindowUpdate(0, event.flow_control_bytes));
          continue;
        }
        if (it->second.head_answered) {
          // The stream was already answered from its headers: discard the
          // payload but return flow-control credit so the client can finish
          // sending and the connection stays usable for other streams.
          if (!event.data.empty()) {
            client.Write(
                connection.SendWindowUpdate(0, event.flow_control_bytes));
            client.Write(connection.SendWindowUpdate(event.stream_id,
                                                     event.flow_control_bytes));
          }
          continue;
        }
        if (it->second.started) {
          client.Write(connection.SendRst(event.stream_id, 5));
          if (!event.data.empty())
            client.Write(
                connection.SendWindowUpdate(0, event.flow_control_bytes));
          continue;
        }
        it->second.body += event.data;
        if (it->second.body.size() > BufferedBodyLimit()) {
          // ENHANCE_YOUR_CALM: the request exceeded the proxy's bounded
          // buffering ceiling. Do not grant more flow-control credit.
          client.Write(connection.SendRst(event.stream_id, 0xb));
          *error = "request_body_too_large";
          return false;
        }
        if (!event.data.empty()) {
          client.Write(
              connection.SendWindowUpdate(0, event.flow_control_bytes));
          client.Write(connection.SendWindowUpdate(event.stream_id,
                                                   event.flow_control_bytes));
        }
        if (event.end_stream) start(event.stream_id);
      } else if (event.kind == H2EventKind::kRstStream) {
        auto it = pending.find(event.stream_id);
        if (it != pending.end()) {
          cancel(it->second.pipe);
          pending.erase(it);
        }
      } else if (event.kind == H2EventKind::kGoAway) {
        goaway_received = true;
      }
    }
  }
  if (!goaway_received) {
    uint32_t last_stream_id = 0;
    for (const auto& item : pending)
      last_stream_id = std::max(last_stream_id, item.first);
    client.Write(connection.SendGoAway(last_stream_id, 0));
  }
  return true;
}
}  // namespace aquascope::runtime
