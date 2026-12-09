#ifndef AQUASCOPE_HTTP2_HPACK_H
#define AQUASCOPE_HTTP2_HPACK_H

#include <cstddef>
#include <cstdint>
#include <deque>
#include <string>
#include <utility>
#include <vector>

namespace aquascope::http2 {

struct HpackHeader {
  std::string name;
  std::string value;
};

class HpackDecoder {
 public:
  explicit HpackDecoder(std::size_t max_table_size = 4096);

  bool Decode(const std::string& block, std::vector<HpackHeader>* headers,
              std::string* error);
  std::size_t DynamicEntries() const;
  std::size_t DynamicBytes() const;

 private:
  bool DecodeInteger(const std::string& block, std::size_t* position,
                     int prefix_bits, uint64_t* out, std::string* error);
  bool DecodeString(const std::string& block, std::size_t* position,
                    std::string* out, std::string* error);
  bool Lookup(std::size_t index, HpackHeader* header) const;
  void AddDynamic(const HpackHeader& header);
  void Evict();

  std::size_t max_table_size_ = 4096;
  std::size_t table_size_ = 0;
  std::deque<HpackHeader> dynamic_;
};

class HpackEncoder {
 public:
  std::string Encode(const std::vector<HpackHeader>& headers,
                     bool use_huffman = false);
  std::size_t DynamicEntries() const;

 private:
  bool FindStatic(const HpackHeader& header, std::size_t* name_index,
                  bool* exact) const;
  bool FindDynamic(const HpackHeader& header, std::size_t* index) const;
  void AddDynamic(const HpackHeader& header);
  void Evict();

  std::size_t max_table_size_ = 4096;
  std::size_t table_size_ = 0;
  std::deque<HpackHeader> dynamic_;
};

const std::vector<std::pair<std::string, std::string>>& HpackStaticTable();

}  // namespace aquascope::http2

#endif