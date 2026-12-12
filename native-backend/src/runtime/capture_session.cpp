#include "capture_session.h"

#include <algorithm>
#include <chrono>
#include <cstring>

#include "../storage/json_value.h"

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <netdb.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#endif

namespace aquascope::runtime {
namespace {

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseSocket(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseSocket(RawSocket socket) { ::close(socket); }
#endif

int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

int64_t WallMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

aquascope::http1::SocketHandle ConnectUpstream(const std::string& host,
                                             uint16_t port,
                                             uint32_t timeout_ms) {
  addrinfo hints{};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* result = nullptr;
  if (getaddrinfo(host.c_str(), std::to_string(port).c_str(), &hints, &result) !=
      0) {
    return -1;
  }
  RawSocket handle = kInvalid;
  for (addrinfo* candidate = result; candidate != nullptr;
       candidate = candidate->ai_next) {
    handle = socket(candidate->ai_family, candidate->ai_socktype,
                    candidate->ai_protocol);
    if (handle == kInvalid) {
      continue;
    }
#ifdef _WIN32
    DWORD timeout = timeout_ms;
    setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO,
               reinterpret_cast<const char*>(&timeout), sizeof(timeout));
#else
    timeval timeout{};
    timeout.tv_sec = timeout_ms / 1000;
    timeout.tv_usec = (timeout_ms % 1000) * 1000;
    setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
#endif
    if (connect(handle, candidate->ai_addr,
                static_cast<int>(candidate->ai_addrlen)) == 0) {
      break;
    }
    CloseSocket(handle);
    handle = kInvalid;
  }
  freeaddrinfo(result);
  return static_cast<aquascope::http1::SocketHandle>(handle);
}

}  // namespace

CaptureSession::CaptureSession(capture::BodyStore* bodies,
                               query::CaptureIndex* index,
                               interceptors::InterceptorChain* chain)
    : bodies_(bodies), index_(index), chain_(chain ? chain : &owned_chain_) {}

CaptureSession::~CaptureSession() { Stop(); }

bool CaptureSession::Start(uint16_t port, std::string* error) {
  if (running_.load()) {
    return false;
  }
  if (!listener_.Start(port, error)) {
    return false;
  }
  port_ = listener_.port();
  running_.store(true);
  thread_ = std::thread([this] { Loop(); });
  return true;
}

void CaptureSession::Stop() {
  running_.store(false);
  listener_.Stop(500);
  if(thread_.joinable()) thread_.join();
  {
    std::lock_guard<std::mutex> lock(workers_mutex_);
    for(auto fd:active_) {
#ifdef _WIN32
      shutdown(fd, SD_BOTH);
#else
      shutdown(fd, SHUT_RDWR);
#endif
    }
  }
  for(auto& worker:workers_) if(worker.thread.joinable())worker.thread.join();
  workers_.clear();
  if (h2_pool_ != nullptr) ClearUpstreamH2Pool(h2_pool_.get());
  capturing_.store(false);
}

bool CaptureSession::listening() const {
  return running_.load();
}

void CaptureSession::SetCapturing(bool capturing) {
  capturing_.store(capturing);
}

void CaptureSession::Configure(ProtocolOptions options) {
  std::lock_guard<std::mutex> lock(options_mutex_);
  // An origin leg negotiated with the previous trust material must not serve
  // the new configuration, so the pool is invalidated before it is replaced.
  if (h2_pool_ == nullptr)
    h2_pool_ = MakeUpstreamH2Pool();
  else
    ClearUpstreamH2Pool(h2_pool_.get());
  options.h2_pool = h2_pool_;
  options_ = std::make_unique<ProtocolOptions>(std::move(options));
}

void CaptureSession::Clear() { if (index_) index_->Clear(); recorded_.store(0); }

void CaptureSession::Loop() {
  while (running_.load()) {
    for (auto it = workers_.begin(); it != workers_.end();) {
      if (it->done->load()) { it->thread.join(); it = workers_.erase(it); }
      else ++it;
    }
    net::SocketHandle client = -1;
    if (!listener_.Accept(100, &client)) continue;
    {
      std::lock_guard<std::mutex> lock(workers_mutex_);
      if (active_.size() >= 200) { listener_.CloseConnection(client); continue; }
      active_.insert(client);
    }
    auto done = std::make_shared<std::atomic<bool>>(false);
    workers_.push_back({std::thread([this, client, done] {
      try {
        std::unique_ptr<ProtocolOptions> options;
        { std::lock_guard<std::mutex> lock(options_mutex_); if(options_) options=std::make_unique<ProtocolOptions>(*options_); }
        if (options) {
          net::Stream stream(client);
          ProtocolCapture callbacks;
          callbacks.end = [this](uint64_t id){if(finished_)finished_(id);};
          callbacks.next_id = [this] { return next_record_id_.fetch_add(1); };
          callbacks.begin = [this](const interceptors::Exchange& e) { if(capturing_.load()) Begin(e); };
          callbacks.complete = [this](const interceptors::Exchange& e) { if(capturing_.load()) Record(e); };
          callbacks.bytes = [this](uint64_t id,uint32_t side,const std::string& bytes){if(capturing_.load())Append(id,side,bytes);};
          callbacks.frame = [this](uint64_t id,uint32_t side,const std::string& bytes,uint32_t opcode){if(capturing_.load())Frame(id,side,bytes,opcode);};
          ProtocolSession session(chain_, *options, std::move(callbacks), &running_);
          std::string error; session.Handle(stream, &error);
        } else {
          interceptors::Exchange exchange;
          auto result = http1::RunTransaction(client, ConnectUpstream, *chain_, "http", &exchange, 5000);
          if(result.ok && capturing_.load() && !result.blocked) Record(exchange);
        }
      } catch (...) { /* Per-connection faults do not terminate the listener. */ }
      { std::lock_guard<std::mutex> lock(workers_mutex_); active_.erase(client); listener_.CloseConnection(client); }
      done->store(true);
    }), done});
  }
}

void CaptureSession::Begin(const interceptors::Exchange& e) {
  if (!index_ || !bodies_) return;
  query::RecordSummary summary; summary.record_id=e.request_id;
  summary.method=e.method;summary.url=e.url;summary.protocol=e.protocol;summary.started_ms=WallMs();summary.epoch=static_cast<uint32_t>(e.epoch);
  summary.sequence=static_cast<uint32_t>(e.request_id);summary.applied_version=e.applied_version;
  bodies_->Create(e.request_id,0,0,&summary.request_body_id);
  bodies_->Create(e.request_id,1,0,&summary.response_body_id);
  if(index_->Add(summary)==query::QueryStatus::kOk)recorded_.fetch_add(1);
}

void CaptureSession::Append(uint64_t id,uint32_t direction,const std::string& data) {
  query::RecordSummary summary;
  if(!index_||index_->Find(id,&summary)!=query::QueryStatus::kOk)return;
  uint64_t body=direction?summary.response_body_id:summary.request_body_id;
  bodies_->Append(body,reinterpret_cast<const uint8_t*>(data.data()),data.size(),true);
  bodies_->Flush(body);
  capture::BodyMeta request,response;bodies_->Meta(summary.request_body_id,&request);bodies_->Meta(summary.response_body_id,&response);
  index_->Update(id,summary.status,request.total_bytes,response.total_bytes);
}

void CaptureSession::Frame(uint64_t id,uint32_t direction,const std::string& data,uint32_t opcode) {
  uint32_t count=0;index_->FrameCount(id,&count);
  auto frame=json::Value::Object();frame.Set("index",json::Value::Integer(count));frame.Set("opcode",json::Value::Integer(opcode));
  frame.Set("fin",json::Value::Bool(true));frame.Set("fromClient",json::Value::Bool(direction==0));
  frame.Set("time",json::Value::String(std::to_string(WallMs())));frame.Set("bytes",json::Value::Integer(static_cast<int64_t>(data.size())));
  frame.Set("text",json::Value::String(data.substr(0,4096)));frame.Set("clipped",json::Value::Bool(data.size()>4096));
  index_->AppendFrame(id,json::Serialize(frame));
}

void CaptureSession::Record(const interceptors::Exchange& exchange) {
  if (exchange.request_id != 0) {
    query::RecordSummary summary;
    if(index_->Find(exchange.request_id,&summary)!=query::QueryStatus::kOk)return;
    index_->UpdateIdentity(exchange.request_id,exchange.method,exchange.url,exchange.protocol);
    index_->UpdateDetails(exchange.request_id,exchange.response_reason,exchange.request_headers,exchange.response_headers);
    index_->Update(exchange.request_id,exchange.status,summary.request_bytes,summary.response_bytes);
    Append(exchange.request_id,0,exchange.request_body);Append(exchange.request_id,1,exchange.response_body);
    return;
  }
  if (bodies_ == nullptr || index_ == nullptr) {
    return;
  }
  const uint64_t record_id = next_record_id_++;
  uint64_t request_body = 0;
  uint64_t response_body = 0;
  bodies_->Create(record_id, 0, 0, &request_body);
  if (!exchange.request_body.empty()) {
    bodies_->Append(request_body,
                    reinterpret_cast<const uint8_t*>(exchange.request_body.data()),
                    exchange.request_body.size(), true);
  }
  bodies_->Flush(request_body);
  bodies_->Create(record_id, 1, 0, &response_body);
  if (!exchange.response_body.empty()) {
    bodies_->Append(response_body,
                    reinterpret_cast<const uint8_t*>(exchange.response_body.data()),
                    exchange.response_body.size(), true);
  }
  bodies_->Flush(response_body);

  query::RecordSummary summary;
  summary.record_id = record_id;
  summary.request_body_id = request_body;
  summary.response_body_id = response_body;
  summary.method = exchange.method;
  summary.url = exchange.url;
  summary.status = exchange.status;
  summary.request_bytes = exchange.request_body.size();
  summary.response_bytes = exchange.response_body.size();
  summary.started_ms = WallMs();
  summary.applied_version = exchange.applied_version;
  summary.epoch = exchange.epoch;
  summary.sequence = record_id;
  index_->Add(summary);
  recorded_.fetch_add(1);
}

json::Value CaptureSession::SnapshotValue() const {
  json::Value items = json::Value::Array();
  uint32_t total = 0;
  if (index_ != nullptr) {
    query::QueryPage page;
    if (index_->Query(0, 200, &page) == query::QueryStatus::kOk) {
      total = page.total;
      for (const auto& summary : page.items) {
        json::Value row = json::Value::Object();
        row.Set("id", json::Value::String(std::to_string(summary.record_id)));
        row.Set("method", json::Value::String(summary.method));
        auto start=summary.url.find("://");start=start==std::string::npos?0:start+3;
        auto end=summary.url.find('/',start);
        row.Set("host", json::Value::String(summary.url.substr(start,end==std::string::npos?end:end-start)));
        row.Set("path", json::Value::String(end==std::string::npos?"/":summary.url.substr(end)));
        row.Set("url", json::Value::String(summary.url));
        row.Set("status", json::Value::Integer(summary.status));
        row.Set("reason", json::Value::String(summary.reason));
        row.Set("protocol", json::Value::String(summary.protocol));
        row.Set("time", json::Value::String(std::to_string(summary.started_ms)));
        row.Set("type", json::Value::String("http"));
        row.Set("bytes", json::Value::Integer(static_cast<int64_t>(
                             summary.request_bytes + summary.response_bytes)));
        row.Set("duration", json::Value::String(""));
        row.Set("color", json::Value::String(""));
        items.Push(row);
      }
    }
  }
  json::Value root = json::Value::Object();
  root.Set("version", json::Value::Integer(1));
  root.Set("ready", json::Value::Bool(true));
  root.Set("fallback", json::Value::Bool(false));
  root.Set("running", json::Value::Bool(capturing_.load()));
  root.Set("busy", json::Value::Bool(false));
  root.Set("port", json::Value::Integer(static_cast<int64_t>(port_)));
  root.Set("total", json::Value::Integer(static_cast<int64_t>(total)));
  root.Set("confirmClear", json::Value::Bool(true));
  root.Set("error", json::Value::String(""));
  root.Set("items", items);
  return root;
}

std::string CaptureSession::Snapshot() const {
  return json::Serialize(SnapshotValue());
}

}  // namespace aquascope::runtime