#include "relay.h"

#include "parser.h"

#include <algorithm>
#include <cstddef>

#ifdef _WIN32
#include <winsock2.h>
#else
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

namespace aquascope::http1 {
namespace {

#ifdef _WIN32
using RawSocket = SOCKET;
int RecvRaw(RawSocket socket, char* buffer, int length) {
  return recv(socket, buffer, length, 0);
}
int SendRaw(RawSocket socket, const char* data, int length) {
  return send(socket, data, length, 0);
}
void ShutdownWrite(RawSocket socket) { shutdown(socket, SD_SEND); }
#else
using RawSocket = int;
int RecvRaw(RawSocket socket, char* buffer, int length) {
  return static_cast<int>(recv(socket, buffer, length, 0));
}
int SendRaw(RawSocket socket, const char* data, int length) {
  return static_cast<int>(send(socket, data, length, MSG_NOSIGNAL));
}
void ShutdownWrite(RawSocket socket) { shutdown(socket, SHUT_WR); }
#endif

RawSocket FromHandle(SocketHandle handle) {
  return static_cast<RawSocket>(handle);
}

bool SendAll(SocketHandle handle, const std::string& data, std::string* error) {
  const RawSocket socket = FromHandle(handle);
  std::size_t sent = 0;
  while (sent < data.size()) {
    const int written = SendRaw(
        socket, data.data() + sent,
        static_cast<int>(std::min<std::size_t>(data.size() - sent, 65536)));
    if (written <= 0) {
      *error = "send_failed";
      return false;
    }
    sent += static_cast<std::size_t>(written);
  }
  return true;
}

bool WaitReadable(SocketHandle client, SocketHandle upstream,
                  uint32_t idle_timeout_ms, bool* client_ready,
                  bool* upstream_ready, bool* timed_out) {
  fd_set read_set;
  FD_ZERO(&read_set);
  FD_SET(FromHandle(client), &read_set);
  FD_SET(FromHandle(upstream), &read_set);
  timeval timeout{};
  timeout.tv_sec = static_cast<long>(idle_timeout_ms / 1000);
  timeout.tv_usec = static_cast<long>((idle_timeout_ms % 1000) * 1000);
  const RawSocket max_socket =
      std::max(FromHandle(client), FromHandle(upstream));
  const int selected =
      select(static_cast<int>(max_socket) + 1, &read_set, nullptr, nullptr,
             &timeout);
  *client_ready = selected > 0 && FD_ISSET(FromHandle(client), &read_set) != 0;
  *upstream_ready =
      selected > 0 && FD_ISSET(FromHandle(upstream), &read_set) != 0;
  *timed_out = selected == 0;
  return selected >= 0;
}

std::string ReadUntilHead(SocketHandle handle, std::string buffer,
                          uint32_t idle_timeout_ms, bool* timed_out,
                          std::string* error) {
  while (buffer.find("\r\n\r\n") == std::string::npos) {
    fd_set read_set;
    FD_ZERO(&read_set);
    FD_SET(FromHandle(handle), &read_set);
    timeval timeout{};
    timeout.tv_sec = static_cast<long>(idle_timeout_ms / 1000);
    timeout.tv_usec = static_cast<long>((idle_timeout_ms % 1000) * 1000);
    const int selected =
        select(static_cast<int>(FromHandle(handle)) + 1, &read_set, nullptr,
               nullptr, &timeout);
    if (selected == 0) {
      *timed_out = true;
      return buffer;
    }
    if (selected < 0) {
      *error = "select_failed";
      return buffer;
    }
    char chunk[8192];
    const int received = RecvRaw(FromHandle(handle), chunk, sizeof(chunk));
    if (received <= 0) {
      *error = "peer_closed";
      return buffer;
    }
    buffer.append(chunk, static_cast<std::size_t>(received));
    if (buffer.size() > 1024 * 1024) {
      *error = "head_too_large";
      return buffer;
    }
  }
  return buffer;
}

bool ReadExact(SocketHandle handle, std::string* buffer, uint64_t length,
               uint32_t idle_timeout_ms, std::string* error) {
  while (buffer->size() < length) {
    fd_set read_set;
    FD_ZERO(&read_set);
    FD_SET(FromHandle(handle), &read_set);
    timeval timeout{};
    timeout.tv_sec = static_cast<long>(idle_timeout_ms / 1000);
    timeout.tv_usec = static_cast<long>((idle_timeout_ms % 1000) * 1000);
    const int selected =
        select(static_cast<int>(FromHandle(handle)) + 1, &read_set, nullptr,
               nullptr, &timeout);
    if (selected <= 0) {
      *error = selected == 0 ? "idle_timeout" : "select_failed";
      return false;
    }
    char chunk[8192];
    const int received = RecvRaw(FromHandle(handle), chunk, sizeof(chunk));
    if (received <= 0) {
      *error = "peer_closed";
      return false;
    }
    buffer->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

}  // namespace

RelayResult RelayBidirectional(SocketHandle client, SocketHandle upstream,
                               const std::string& initial_client_bytes,
                               uint32_t idle_timeout_ms) {
  RelayResult result;
  if (!initial_client_bytes.empty() &&
      !SendAll(upstream, initial_client_bytes, &result.error)) {
    return result;
  }
  result.client_to_upstream += initial_client_bytes.size();

  bool client_open = true;
  bool upstream_open = true;
  while (client_open || upstream_open) {
    bool client_ready = false;
    bool upstream_ready = false;
    bool timed_out = false;
    if (!WaitReadable(client, upstream, idle_timeout_ms, &client_ready,
                      &upstream_ready, &timed_out)) {
      result.error = "select_failed";
      return result;
    }
    if (timed_out) {
      result.idle_timeout = true;
      result.ok = true;
      return result;
    }
    if (client_ready) {
      char chunk[8192];
      const int received = RecvRaw(FromHandle(client), chunk, sizeof(chunk));
      if (received <= 0) {
        client_open = false;
        ShutdownWrite(FromHandle(upstream));
      } else {
        const std::string data(chunk, static_cast<std::size_t>(received));
        if (!SendAll(upstream, data, &result.error)) {
          return result;
        }
        result.client_to_upstream += data.size();
      }
    }
    if (upstream_ready) {
      char chunk[8192];
      const int received = RecvRaw(FromHandle(upstream), chunk, sizeof(chunk));
      if (received <= 0) {
        upstream_open = false;
        ShutdownWrite(FromHandle(client));
      } else {
        const std::string data(chunk, static_cast<std::size_t>(received));
        if (!SendAll(client, data, &result.error)) {
          return result;
        }
        result.upstream_to_client += data.size();
      }
    }
  }
  result.ok = true;
  return result;
}

ForwardResult ForwardHttpOnce(SocketHandle client, SocketHandle upstream,
                              const std::string& buffered,
                              uint32_t idle_timeout_ms) {
  ForwardResult result;
  bool timed_out = false;
  std::string head_buffer = ReadUntilHead(client, buffered, idle_timeout_ms,
                                          &timed_out, &result.error);
  if (timed_out) {
    result.idle_timeout = true;
    result.error = "request_head_timeout";
    return result;
  }
  if (!result.error.empty()) {
    return result;
  }

  RequestHead request;
  std::size_t consumed = 0;
  if (ParseRequestHead(head_buffer, &consumed, &request, &result.error) !=
      ParseStatus::kOk) {
    return result;
  }
  result.request_head = head_buffer.substr(0, consumed);

  const BodyFraming framing = FramingFromHeaders(request.headers, false);
  std::string forwarded = result.request_head;
  std::string body = head_buffer.substr(consumed);

  if (framing.kind == BodyKind::kContentLength) {
    if (!ReadExact(client, &body, framing.length, idle_timeout_ms,
                   &result.error)) {
      return result;
    }
    result.request_body_bytes = framing.length;
    forwarded += body.substr(0, framing.length);
  } else if (framing.kind == BodyKind::kChunked) {
    while (true) {
      const ChunkedResult chunked = DecodeChunked(body);
      if (chunked.status == ParseStatus::kOk) {
        forwarded += chunked.raw;
        result.request_body_bytes = chunked.payload_bytes;
        break;
      }
      if (chunked.status == ParseStatus::kInvalid) {
        result.error = chunked.error;
        return result;
      }
      fd_set read_set;
      FD_ZERO(&read_set);
      FD_SET(FromHandle(client), &read_set);
      timeval timeout{};
      timeout.tv_sec = static_cast<long>(idle_timeout_ms / 1000);
      timeout.tv_usec = static_cast<long>((idle_timeout_ms % 1000) * 1000);
      const int selected =
          select(static_cast<int>(FromHandle(client)) + 1, &read_set, nullptr,
                 nullptr, &timeout);
      if (selected <= 0) {
        result.error = selected == 0 ? "idle_timeout" : "select_failed";
        return result;
      }
      char chunk[8192];
      const int received = RecvRaw(FromHandle(client), chunk, sizeof(chunk));
      if (received <= 0) {
        result.error = "peer_closed";
        return result;
      }
      body.append(chunk, static_cast<std::size_t>(received));
    }
  } else {
    forwarded += body;
    result.request_body_bytes = body.size();
  }

  if (!SendAll(upstream, forwarded, &result.error)) {
    return result;
  }

  std::string response_buffer;
  bool response_timeout = false;
  response_buffer = ReadUntilHead(upstream, response_buffer, idle_timeout_ms,
                                  &response_timeout, &result.error);
  if (response_timeout) {
    result.idle_timeout = true;
    result.error = "response_head_timeout";
    return result;
  }
  if (!result.error.empty()) {
    return result;
  }
  ResponseHead response;
  std::size_t response_consumed = 0;
  if (ParseResponseHead(response_buffer, &response_consumed, &response,
                        &result.error) != ParseStatus::kOk) {
    return result;
  }
  result.response_head = response_buffer.substr(0, response_consumed);
  result.response_keep_alive = ResponseKeepAlive(response);

  std::string response_body = response_buffer.substr(response_consumed);
  const BodyFraming response_framing =
      FramingFromHeaders(response.headers, true);
  std::string outbound = result.response_head;

  if (response_framing.kind == BodyKind::kContentLength) {
    if (!ReadExact(upstream, &response_body, response_framing.length,
                   idle_timeout_ms, &result.error)) {
      return result;
    }
    result.response_body_bytes = response_framing.length;
    outbound += response_body.substr(0, response_framing.length);
  } else if (response_framing.kind == BodyKind::kChunked) {
    while (true) {
      const ChunkedResult chunked = DecodeChunked(response_body);
      if (chunked.status == ParseStatus::kOk) {
        outbound += chunked.raw;
        result.response_body_bytes = chunked.payload_bytes;
        break;
      }
      if (chunked.status == ParseStatus::kInvalid) {
        result.error = chunked.error;
        return result;
      }
      fd_set read_set;
      FD_ZERO(&read_set);
      FD_SET(FromHandle(upstream), &read_set);
      timeval timeout{};
      timeout.tv_sec = static_cast<long>(idle_timeout_ms / 1000);
      timeout.tv_usec = static_cast<long>((idle_timeout_ms % 1000) * 1000);
      const int selected =
          select(static_cast<int>(FromHandle(upstream)) + 1, &read_set, nullptr,
                 nullptr, &timeout);
      if (selected <= 0) {
        result.error = selected == 0 ? "idle_timeout" : "select_failed";
        return result;
      }
      char chunk[8192];
      const int received = RecvRaw(FromHandle(upstream), chunk, sizeof(chunk));
      if (received <= 0) {
        result.error = "peer_closed";
        return result;
      }
      response_body.append(chunk, static_cast<std::size_t>(received));
    }
  } else if (response_framing.kind == BodyKind::kUntilClose) {
    while (true) {
      fd_set read_set;
      FD_ZERO(&read_set);
      FD_SET(FromHandle(upstream), &read_set);
      timeval timeout{};
      timeout.tv_sec = static_cast<long>(idle_timeout_ms / 1000);
      timeout.tv_usec = static_cast<long>((idle_timeout_ms % 1000) * 1000);
      const int selected =
          select(static_cast<int>(FromHandle(upstream)) + 1, &read_set, nullptr,
                 nullptr, &timeout);
      if (selected <= 0) {
        if (selected == 0) {
          result.idle_timeout = true;
        }
        break;
      }
      char chunk[8192];
      const int received = RecvRaw(FromHandle(upstream), chunk, sizeof(chunk));
      if (received <= 0) {
        break;
      }
      response_body.append(chunk, static_cast<std::size_t>(received));
    }
    outbound += response_body;
    result.response_body_bytes = response_body.size();
  } else {
    outbound += response_body;
  }

  if (!SendAll(client, outbound, &result.error)) {
    return result;
  }
  result.ok = true;
  return result;
}

}  // namespace aquascope::http1