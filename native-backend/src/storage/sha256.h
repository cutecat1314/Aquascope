#ifndef AQUASCOPE_STORAGE_SHA256_H
#define AQUASCOPE_STORAGE_SHA256_H

#include <cstddef>
#include <cstdint>
#include <array>
#include <string>

namespace aquascope::crypto {

class Sha256 {
 public:
  Sha256();
  void Update(const uint8_t* data, std::size_t length);
  void Update(const std::string& data);
  std::string FinalHex();

 private:
  void TransformBuffer();

  std::array<uint32_t, 8> state_;
  std::array<uint8_t, 64> buffer_{};
  std::size_t buffer_size_ = 0;
  uint64_t total_bytes_ = 0;
  bool finalized_ = false;
};

std::string Sha256Hex(const std::string& data);
std::string Sha256Hex(const uint8_t* data, std::size_t length);

}  // namespace aquascope::crypto

#endif