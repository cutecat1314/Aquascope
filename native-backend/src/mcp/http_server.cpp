#include "http_server.h"

#include <algorithm>
#include <cstring>
#include <chrono>
#include <stdexcept>

#include "../http1/parser.h"
#include "../storage/json_value.h"

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netdb.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#endif

namespace aquascope::mcp {
namespace {

constexpr std::size_t kMaxRequestBytes = 8u * 1024u * 1024u;

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseSocket(RawSocket socket) { closesocket(socket); }
void ShutdownSocket(RawSocket socket) { shutdown(socket, SD_BOTH); }
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseSocket(RawSocket socket) { ::close(socket); }
void ShutdownSocket(RawSocket socket) { shutdown(socket, SHUT_RDWR); }
#endif

bool SendAll(RawSocket socket, const std::string& data) {
  std::size_t sent = 0;
  while (sent < data.size()) {
    const int written =
        send(socket, data.data() + sent, static_cast<int>(data.size() - sent), 0);
    if (written <= 0) {
      return false;
    }
    sent += static_cast<std::size_t>(written);
  }
  return true;
}

std::string JsonError(const json::Value& id, int code,
                      const std::string& message) {
  json::Value error = json::Value::Object();
  error.Set("code", json::Value::Integer(code));
  error.Set("message", json::Value::String(message));
  json::Value response = json::Value::Object();
  response.Set("jsonrpc", json::Value::String("2.0"));
  response.Set("id", id);
  response.Set("error", error);
  return json::Serialize(response);
}

std::string JsonResult(const json::Value& id, const json::Value& result) {
  json::Value response = json::Value::Object();
  response.Set("jsonrpc", json::Value::String("2.0"));
  response.Set("id", id);
  response.Set("result", result);
  return json::Serialize(response);
}

}  // namespace

McpHttpServer::McpHttpServer() = default;

McpHttpServer::~McpHttpServer() { Stop(); }

intptr_t McpHttpServer::CreateListener(const std::string& host, uint16_t port,
                                       std::string* error) {
  addrinfo hints{};
  hints.ai_family = AF_INET;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* result = nullptr;
  const std::string port_text = std::to_string(port);
  if (getaddrinfo(host.c_str(), port_text.c_str(), &hints, &result) != 0) {
    if (error != nullptr) {
      *error = "dns_failed";
    }
    return -1;
  }
  RawSocket socket_handle = kInvalid;
  for (addrinfo* candidate = result; candidate != nullptr;
       candidate = candidate->ai_next) {
    socket_handle = socket(candidate->ai_family, candidate->ai_socktype,
                           candidate->ai_protocol);
    if (socket_handle == kInvalid) {
      continue;
    }
    const char reuse = 1;
    setsockopt(socket_handle, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
    if (bind(socket_handle, candidate->ai_addr,
             static_cast<int>(candidate->ai_addrlen)) == 0 &&
        listen(socket_handle, 8) == 0) {
      break;
    }
    CloseSocket(socket_handle);
    socket_handle = kInvalid;
  }
  freeaddrinfo(result);
  if (socket_handle == kInvalid && error != nullptr) {
    *error = "mcp_bind_failed";
  }
  return static_cast<intptr_t>(socket_handle);
}

bool McpHttpServer::Start(const std::string& host, uint16_t port,
                          const AuthConfig& config, McpContext* context,
                          std::string* error) {
  if (running_.load()) {
    return false;
  }
  if (host != "127.0.0.1") {
    state_ = ServerState::kFailed;
    if (error != nullptr) *error = "mcp_loopback_required";
    return false;
  }
  state_ = ServerState::kStarting;
  const intptr_t listener = CreateListener(host, port, error);
  if (listener < 0) {
    state_ = ServerState::kFailed;
    return false;
  }
  listener_ = listener;
  host_ = host;
  sockaddr_in bound{};
#ifdef _WIN32
  int bound_length = sizeof(bound);
#else
  socklen_t bound_length = sizeof(bound);
#endif
  getsockname(static_cast<RawSocket>(listener),
              reinterpret_cast<sockaddr*>(&bound), &bound_length);
  port_ = port == 0 ? ntohs(bound.sin_port) : port;
  config_ = config;
  limiter_.Reset();
  context_ = context;
  {
    std::lock_guard<std::mutex> lock(connections_mutex_);
    pending_.clear();
    active_.clear();
    connection_count_ = 0;
    accepting_ = true;
  }
  running_.store(true);
  state_ = ServerState::kRunning;
  workers_.reserve(kWorkerThreads);
  for (std::size_t index = 0; index < kWorkerThreads; ++index) {
    workers_.emplace_back([this] { Worker(); });
  }
  thread_ = std::thread([this] { Loop(); });
  return true;
}

void McpHttpServer::Stop() {
  if (!running_.exchange(false)) {
    if (listener_ >= 0) {
      CloseSocket(static_cast<RawSocket>(listener_));
      listener_ = -1;
    }
    state_ = ServerState::kStopped;
    return;
  }
  state_ = ServerState::kStopping;
  if (listener_ >= 0) {
    ShutdownSocket(static_cast<RawSocket>(listener_));
    CloseSocket(static_cast<RawSocket>(listener_));
    listener_ = -1;
  }
  CloseAllConnections();
  if (thread_.joinable()) {
    thread_.join();
  }
  for (auto& worker : workers_) {
    if (worker.joinable()) {
      worker.join();
    }
  }
  workers_.clear();
  {
    std::lock_guard<std::mutex> lock(connections_mutex_);
    pending_.clear();
    active_.clear();
    connection_count_ = 0;
  }
  state_ = ServerState::kStopped;
}

bool McpHttpServer::Reconfigure(const std::string& host, uint16_t port,
                                std::string* error) {
  Stop();
  return Start(host, port, config_, context_, error);
}

void McpHttpServer::Loop() {
  const RawSocket listener = static_cast<RawSocket>(listener_);
  while (running_.load()) {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) {
      if (!running_.load()) {
        break;
      }
      continue;
    }
    std::lock_guard<std::mutex> lock(connections_mutex_);
    if (!accepting_ || connection_count_ >= kMaxConnections) {
      CloseSocket(client);
      continue;
    }
    ++connection_count_;
    pending_.push_back(static_cast<intptr_t>(client));
    connections_cv_.notify_one();
  }
}

void McpHttpServer::Worker() {
  for (;;) {
    intptr_t client_handle = -1;
    {
      std::unique_lock<std::mutex> lock(connections_mutex_);
      connections_cv_.wait(lock, [this] {
        return !pending_.empty() || !accepting_;
      });
      if (pending_.empty()) {
        if (!accepting_) {
          return;
        }
        continue;
      }
      client_handle = pending_.front();
      pending_.pop_front();
      active_.insert(client_handle);
    }

    try {
      HandleConnection(client_handle);
    } catch (...) {
      // The connection is closed below, after it leaves the active set.
    }

    {
      std::lock_guard<std::mutex> lock(connections_mutex_);
      active_.erase(client_handle);
      --connection_count_;
      CloseSocket(static_cast<RawSocket>(client_handle));
    }
    connections_cv_.notify_all();
  }
}

void McpHttpServer::CloseAllConnections() {
  {
    std::lock_guard<std::mutex> lock(connections_mutex_);
    accepting_ = false;
    for (const intptr_t client : pending_) {
      ShutdownSocket(static_cast<RawSocket>(client));
    }
    for (const intptr_t client : active_) {
      ShutdownSocket(static_cast<RawSocket>(client));
    }
  }
  connections_cv_.notify_all();
}

void McpHttpServer::HandleConnection(intptr_t client_handle) {
  const RawSocket client = static_cast<RawSocket>(client_handle);
#ifdef _WIN32
  DWORD timeout = 2000;
  setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,reinterpret_cast<const char*>(&timeout),sizeof(timeout));
  setsockopt(client,SOL_SOCKET,SO_SNDTIMEO,reinterpret_cast<const char*>(&timeout),sizeof(timeout));
#else
  timeval timeout{2,0};
  setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
  setsockopt(client,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));
#endif
  std::string raw;
  char chunk[8192];
  while (raw.find("\r\n\r\n") == std::string::npos) {
    const int received = recv(client, chunk, sizeof(chunk), 0);
    if (received <= 0) {
      return;
    }
    raw.append(chunk, static_cast<std::size_t>(received));
    if (raw.size() > kMaxRequestBytes) {
      return;
    }
  }
  const std::size_t head_end = raw.find("\r\n\r\n") + 4;
  aquascope::http1::RequestHead head;
  std::size_t consumed = 0;
  std::string parse_error;
  if (aquascope::http1::ParseRequestHead(raw.substr(0, head_end), &consumed, &head,
                                        &parse_error) !=
      aquascope::http1::ParseStatus::kOk) {
    const std::string response =
        "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    SendAll(client, response);
    return;
  }
  std::string body = raw.substr(head_end);
  std::size_t content_length = 0;
  const auto lengths = aquascope::http1::HeaderValues(head.headers, "Content-Length");
  if (!lengths.empty()) {
    try { std::size_t used;content_length=std::stoull(lengths.front(),&used);if(used!=lengths.front().size()||content_length>kMaxRequestBytes)throw std::runtime_error("invalid_length"); }
    catch(...){SendAll(client,"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");return;}
  }
  while (body.size() < content_length) {
    const int received = recv(client, chunk,
                              static_cast<int>(
                                  std::min(sizeof(chunk),
                                           content_length - body.size())),
                              0);
    if (received <= 0) {
      // Never parse or dispatch a prefix as though the declared request body
      // were complete. A syntactically valid JSON prefix is still truncated
      // HTTP framing and must not reach authentication or tool invocation.
      SendAll(client,
              "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n"
              "Connection: close\r\n\r\n");
      return;
    }
    body.append(chunk, static_cast<std::size_t>(received));
  }
  if (body.size() != content_length) {
    SendAll(client,
            "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n"
            "Connection: close\r\n\r\n");
    return;
  }
  const auto authorization =
      aquascope::http1::HeaderValues(head.headers, "Authorization");
  Request request;
  request.method = head.method;
  request.path = head.target;
  request.authorization = authorization.empty() ? std::string() : authorization.front();
  request.body = body;
  AuthResult auth;
  {
    std::lock_guard<std::mutex> lock(auth_mutex_);
    auth = limiter_.Authenticate(request.authorization, config_,
        std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now().time_since_epoch()).count());
  }
  Response response;
  if (auth.status != AuthStatus::kAuthorized) {
    if (context_ && context_->audit) context_->audit("authentication", false);
    response.status = auth.status == AuthStatus::kRateLimited ? 429 : 401;
    response.www_authenticate = auth.www_authenticate;
    if (auth.retry_after_seconds > 0) {
      response.retry_after = std::to_string(auth.retry_after_seconds);
    }
  } else if (request.path == "/mcp" && request.method == "POST") {
    AuthConfig permissive;
    permissive.required = false;
    request.authorization.clear();
    response = Handle(request, permissive, nullptr, 0);
    json::Value document;
    if (json::Parse(body, &document).ok && document.IsObject()) {
      const json::Value* method = document.Find("method");
      const json::Value* id = document.Find("id");
      const json::Value request_id = id ? *id : json::Value::Null();
      if (method != nullptr && method->AsString("") == "tools/call") {
        const json::Value* params = document.Find("params");
        const json::Value* name = params != nullptr ? params->Find("name") : nullptr;
        const json::Value* arguments =
            params != nullptr ? params->Find("arguments") : nullptr;
        const std::string arguments_text =
            arguments != nullptr ? json::Serialize(*arguments) : "{}";
        if (name != nullptr && context_ != nullptr) {
          const std::string tool = name->AsString("");
          const McpCallResult call = context_->invoke
              ? context_->invoke(tool, arguments_text)
              : DispatchTool(tool, arguments_text, *context_);
          if (context_->audit) context_->audit(tool, call.ok);
          auto result=json::Value::Object();auto content=json::Value::Array();auto text=json::Value::Object();text.Set("type",json::Value::String("text"));text.Set("text",json::Value::String(call.ok?call.result_json:call.error));content.Push(text);result.Set("content",content);result.Set("isError",json::Value::Bool(!call.ok));
          if (!call.details_json.empty()) {
            json::Value details;
            if (json::Parse(call.details_json, &details).ok)
              result.Set("structuredContent", std::move(details));
          }
          if(!FindTool(tool))response.body=JsonError(request_id,-32602,"unknown_tool");
          else response.body=JsonResult(request_id,result);
        }
      }
    }
  } else {
    AuthConfig permissive;
    permissive.required = false;
    Request setup = request;
    setup.authorization.clear();
    response = Handle(setup, permissive, nullptr, 0);
  }
  std::string wire;
  switch (response.status) {
    case 200:
      wire = "HTTP/1.1 200 OK\r\n";
      break;
    case 202:
      wire = "HTTP/1.1 202 Accepted\r\n";
      break;
    case 400:
      wire = "HTTP/1.1 400 Bad Request\r\n";
      break;
    case 401:
      wire = "HTTP/1.1 401 Unauthorized\r\n";
      break;
    case 404:
      wire = "HTTP/1.1 404 Not Found\r\n";
      break;
    case 405:
      wire = "HTTP/1.1 405 Method Not Allowed\r\n";
      break;
    case 429:
      wire = "HTTP/1.1 429 Too Many Requests\r\n";
      break;
    default:
      wire = "HTTP/1.1 500 Internal Server Error\r\n";
      break;
  }
  wire.append("Content-Type: application/json\r\nContent-Length: ")
      .append(std::to_string(response.body.size()))
      .append("\r\nConnection: close\r\n");
  if (!response.www_authenticate.empty()) {
    wire.append("WWW-Authenticate: ").append(response.www_authenticate).append("\r\n");
  }
  if (!response.retry_after.empty()) {
    wire.append("Retry-After: ").append(response.retry_after).append("\r\n");
  }
  wire.append("\r\n").append(response.body);
  SendAll(client, wire);
}

}  // namespace aquascope::mcp
