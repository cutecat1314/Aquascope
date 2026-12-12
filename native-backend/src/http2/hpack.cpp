#include "hpack.h"

#include "huffman.h"

#include <algorithm>


namespace aquascope::http2 {
namespace {

void AppendInteger(uint64_t value, int prefix_bits, uint8_t flags,
                   std::string* out) {
  const uint64_t prefix_max = (1u << prefix_bits) - 1u;
  if (value < prefix_max) {
    out->push_back(static_cast<char>(flags | value));
    return;
  }
  out->push_back(static_cast<char>(flags | prefix_max));
  value -= prefix_max;
  while (value >= 128) {
    out->push_back(static_cast<char>((value & 0x7f) | 0x80));
    value >>= 7;
  }
  out->push_back(static_cast<char>(value));
}

void AppendString(const std::string& value, bool huffman, std::string* out) {
  if (huffman) {
    const std::string encoded = HuffmanEncode(value);
    AppendInteger(encoded.size(), 7, 0x80, out);
    *out += encoded;
    return;
  }
  AppendInteger(value.size(), 7, 0x00, out);
  *out += value;
}

std::size_t HeaderSize(const HpackHeader& header) {
  return header.name.size() + header.value.size() + 32;
}

}  // namespace

const std::vector<std::pair<std::string, std::string>>& HpackStaticTable() {
  static const std::vector<std::pair<std::string, std::string>> table = {
      {":authority", ""},
      {":method", "GET"},
      {":method", "POST"},
      {":path", "/"},
      {":path", "/index.html"},
      {":scheme", "http"},
      {":scheme", "https"},
      {":status", "200"},
      {":status", "204"},
      {":status", "206"},
      {":status", "304"},
      {":status", "400"},
      {":status", "404"},
      {":status", "500"},
      {"accept-charset", ""},
      {"accept-encoding", "gzip, deflate"},
      {"accept-language", ""},
      {"accept-ranges", ""},
      {"accept", ""},
      {"access-control-allow-origin", ""},
      {"age", ""},
      {"allow", ""},
      {"authorization", ""},
      {"cache-control", ""},
      {"content-disposition", ""},
      {"content-encoding", ""},
      {"content-language", ""},
      {"content-length", ""},
      {"content-location", ""},
      {"content-range", ""},
      {"content-type", ""},
      {"cookie", ""},
      {"date", ""},
      {"etag", ""},
      {"expect", ""},
      {"expires", ""},
      {"from", ""},
      {"host", ""},
      {"if-match", ""},
      {"if-modified-since", ""},
      {"if-none-match", ""},
      {"if-range", ""},
      {"if-unmodified-since", ""},
      {"last-modified", ""},
      {"link", ""},
      {"location", ""},
      {"max-forwards", ""},
      {"proxy-authenticate", ""},
      {"proxy-authorization", ""},
      {"range", ""},
      {"referer", ""},
      {"refresh", ""},
      {"retry-after", ""},
      {"server", ""},
      {"set-cookie", ""},
      {"strict-transport-security", ""},
      {"transfer-encoding", ""},
      {"user-agent", ""},
      {"vary", ""},
      {"via", ""},
      {"www-authenticate", ""},
  };
  return table;
}

HpackDecoder::HpackDecoder(std::size_t max_table_size)
    : max_table_size_(max_table_size) {}

bool HpackDecoder::Lookup(std::size_t index, HpackHeader* header) const {
  const auto& table = HpackStaticTable();
  if (index == 0) {
    return false;
  }
  if (index <= table.size()) {
    *header = {table[index - 1].first, table[index - 1].second};
    return true;
  }
  const std::size_t dynamic_index = index - table.size() - 1;
  if (dynamic_index >= dynamic_.size()) {
    return false;
  }
  *header = dynamic_[dynamic_index];
  return true;
}

bool HpackDecoder::DecodeInteger(const std::string& block,
                                 std::size_t* position, int prefix_bits,
                                 uint64_t* out, std::string* error) {
  if (*position >= block.size()) {
    *error = "hpack_truncated";
    return false;
  }
  const uint64_t prefix_max = (1u << prefix_bits) - 1u;
  uint64_t value = static_cast<uint8_t>(block[*position]) & prefix_max;
  ++(*position);
  if (value < prefix_max) {
    *out = value;
    return true;
  }
  int shift = 0;
  while (true) {
    if (*position >= block.size()) {
      *error = "hpack_truncated_integer";
      return false;
    }
    const uint8_t byte = static_cast<uint8_t>(block[*position]);
    ++(*position);
    value += static_cast<uint64_t>(byte & 0x7f) << shift;
    if ((byte & 0x80) == 0) {
      break;
    }
    shift += 7;
    if (shift > 56) {
      *error = "hpack_integer_overflow";
      return false;
    }
  }
  *out = value;
  return true;
}

bool HpackDecoder::DecodeString(const std::string& block,
                                std::size_t* position, std::string* out,
                                std::string* error) {
  if (*position >= block.size()) {
    *error = "hpack_truncated_string";
    return false;
  }
  // A literal field that reuses an indexed name starts from the static or
  // dynamic entry, whose value may be non empty (":path" is "/", "age" is "",
  // "accept-encoding" is "gzip, deflate"). The literal string replaces that
  // value, and HuffmanDecode appends, so the buffer has to be cleared here or
  // the table value is glued in front of every Huffman coded literal.
  out->clear();
  const bool huffman = (static_cast<uint8_t>(block[*position]) & 0x80) != 0;
  uint64_t length = 0;
  if (!DecodeInteger(block, position, 7, &length, error)) {
    return false;
  }
  if (*position + length > block.size()) {
    *error = "hpack_truncated_string";
    return false;
  }
  if (huffman) {
    const std::string encoded =
        block.substr(*position, static_cast<std::size_t>(length));
    *position += static_cast<std::size_t>(length);
    return HuffmanDecode(encoded, out, error);
  }
  *out = block.substr(*position, static_cast<std::size_t>(length));
  *position += static_cast<std::size_t>(length);
  return true;
}

void HpackDecoder::Evict() {
  while (table_size_ > max_table_size_ && !dynamic_.empty()) {
    table_size_ -= HeaderSize(dynamic_.back());
    dynamic_.pop_back();
  }
}

void HpackDecoder::AddDynamic(const HpackHeader& header) {
  dynamic_.push_front(header);
  table_size_ += HeaderSize(header);
  Evict();
}

bool HpackDecoder::Decode(const std::string& block,
                          std::vector<HpackHeader>* headers,
                          std::string* error) {
  if (headers == nullptr) {
    return false;
  }
  headers->clear();
  std::size_t position = 0;
  while (position < block.size()) {
    const uint8_t byte = static_cast<uint8_t>(block[position]);
    if ((byte & 0x80) != 0) {
      uint64_t index = 0;
      if (!DecodeInteger(block, &position, 7, &index, error)) {
        return false;
      }
      HpackHeader header;
      if (!Lookup(index, &header)) {
        *error = "hpack_invalid_index";
        return false;
      }
      headers->push_back(std::move(header));
      continue;
    }
    if ((byte & 0xe0) == 0x20) {
      // 001xxxxx: dynamic table size update. Only the top three bits identify
      // this representation; 01xxxxxx (index >= 32 literal names) must not be
      // mistaken for a size update.
      uint64_t size = 0;
      if (!DecodeInteger(block, &position, 5, &size, error)) {
        return false;
      }
      if (size > max_table_size_) {
        // A decoder may only shrink the table unless the peer was explicitly
        // configured with a larger maximum. This decoder never advertises a
        // larger SETTINGS_HEADER_TABLE_SIZE, so accepting a huge update would
        // only let a malicious peer grow state before eviction.
        *error = "hpack_table_size_too_large";
        return false;
      }
      max_table_size_ = static_cast<std::size_t>(size);
      Evict();
      continue;
    }
    if ((byte & 0x40) != 0) {
      uint64_t index = 0;
      if (!DecodeInteger(block, &position, 6, &index, error)) {
        return false;
      }
      HpackHeader header;
      if (index == 0) {
        if (!DecodeString(block, &position, &header.name, error) ||
            !DecodeString(block, &position, &header.value, error)) {
          return false;
        }
      } else {
        if (!Lookup(index, &header)) {
          *error = "hpack_invalid_index";
          return false;
        }
        if (!DecodeString(block, &position, &header.value, error)) {
          return false;
        }
      }
      AddDynamic(header);
      headers->push_back(std::move(header));
      continue;
    }
    uint64_t index = 0;
    if (!DecodeInteger(block, &position, 4, &index, error)) {
      return false;
    }
    HpackHeader header;
    if (index == 0) {
      if (!DecodeString(block, &position, &header.name, error) ||
          !DecodeString(block, &position, &header.value, error)) {
        return false;
      }
    } else {
      if (!Lookup(index, &header)) {
        *error = "hpack_invalid_index";
        return false;
      }
      if (!DecodeString(block, &position, &header.value, error)) {
        return false;
      }
    }
    headers->push_back(std::move(header));
  }
  return true;
}

std::size_t HpackDecoder::DynamicEntries() const { return dynamic_.size(); }
std::size_t HpackDecoder::DynamicBytes() const { return table_size_; }

bool HpackEncoder::FindStatic(const HpackHeader& header,
                              std::size_t* name_index, bool* exact) const {
  const auto& table = HpackStaticTable();
  for (std::size_t index = 0; index < table.size(); ++index) {
    if (table[index].first != header.name) {
      continue;
    }
    *name_index = index + 1;
    if (table[index].second == header.value) {
      *exact = true;
      return true;
    }
    *exact = false;
    return true;
  }
  return false;
}

bool HpackEncoder::FindDynamic(const HpackHeader& header,
                               std::size_t* index) const {
  for (std::size_t offset = 0; offset < dynamic_.size(); ++offset) {
    if (dynamic_[offset].name == header.name &&
        dynamic_[offset].value == header.value) {
      *index = HpackStaticTable().size() + offset + 1;
      return true;
    }
  }
  return false;
}

void HpackEncoder::Evict() {
  while (table_size_ > max_table_size_ && !dynamic_.empty()) {
    table_size_ -= HeaderSize(dynamic_.back());
    dynamic_.pop_back();
  }
}

void HpackEncoder::AddDynamic(const HpackHeader& header) {
  dynamic_.push_front(header);
  table_size_ += HeaderSize(header);
  Evict();
}

std::string HpackEncoder::Encode(const std::vector<HpackHeader>& headers,
                                 bool use_huffman) {
  std::string out;
  std::size_t name_index = 0;
  bool exact = false;
  for (const HpackHeader& header : headers) {
    std::size_t dynamic_index = 0;
    if (FindDynamic(header, &dynamic_index)) {
      AppendInteger(dynamic_index, 7, 0x80, &out);
      continue;
    }
    if (FindStatic(header, &name_index, &exact)) {
      if (exact) {
        AppendInteger(name_index, 7, 0x80, &out);
        continue;
      }
      AppendInteger(name_index, 6, 0x40, &out);
    } else {
      out.push_back(0x40);
      AppendString(header.name, use_huffman, &out);
    }
    AppendString(header.value, use_huffman, &out);
    AddDynamic(header);
  }
  return out;
}

std::size_t HpackEncoder::DynamicEntries() const { return dynamic_.size(); }

}  // namespace aquascope::http2