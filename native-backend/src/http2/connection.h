#ifndef AQUASCOPE_HTTP2_CONNECTION_H
#define AQUASCOPE_HTTP2_CONNECTION_H

#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "frame.h"
#include "hpack.h"

namespace aquascope::http2 {

enum class H2EventKind {
  kHeaders = 0,
  kData = 1,
  kSettings = 2,
  kWindowUpdate = 3,
  kRstStream = 4,
  kGoAway = 5,
  kPing = 6,
};

struct H2Event {
  H2EventKind kind = H2EventKind::kHeaders;
  uint32_t stream_id = 0;
  std::vector<HpackHeader> headers;
  std::string data;
  bool end_stream = false;
  std::vector<Setting> settings;
  bool ack = false;
  uint32_t error_code = 0;
  uint32_t flow_control_bytes = 0;
};

class H2Connection {
 public:
  explicit H2Connection(bool server);

  bool Receive(const std::string& bytes, std::vector<H2Event>* events,
               std::string* error);
  std::string SendHeaders(uint32_t stream_id,
                          const std::vector<HpackHeader>& headers,
                          bool end_stream);
  std::string SendData(uint32_t stream_id, const std::string& data,
                       bool end_stream);
  std::string SendSettingsAck();
  std::string SendRst(uint32_t stream_id, uint32_t error_code);
  std::string SendGoAway(uint32_t last_stream_id, uint32_t error_code);
  std::string SendWindowUpdate(uint32_t stream_id, uint32_t increment);

  uint32_t SendWindow(uint32_t stream_id) const;
  bool goaway() const { return goaway_; }
  std::size_t ActiveStreams() const { return streams_.size(); }

 private:
  bool server_;
  std::string buffer_;
  HpackDecoder decoder_;
  HpackEncoder encoder_;
  std::map<uint32_t, int64_t> streams_;
  int64_t connection_window_ = 65535;
  uint32_t initial_window_ = 65535;
  uint32_t max_frame_size_ = 16384;
  bool goaway_ = false;
  std::map<uint32_t, std::string> pending_headers_;
  std::map<uint32_t, bool> pending_end_;
};

}  // namespace aquascope::http2

#endif
