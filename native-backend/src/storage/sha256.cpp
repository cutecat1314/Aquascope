#include "sha256.h"

#include <array>
#include <cstdio>
#include <cstring>
#include <vector>

namespace aquascope::crypto {
namespace {

constexpr std::array<uint32_t, 64> kRoundConstants = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};

inline uint32_t RotateRight(uint32_t value, int bits) {
  return (value >> bits) | (value << (32 - bits));
}

void Transform(const uint8_t* block, std::array<uint32_t, 8>* state) {
  uint32_t schedule[64] = {0};
  for (int index = 0; index < 16; ++index) {
    schedule[index] = (static_cast<uint32_t>(block[index * 4]) << 24) |
                      (static_cast<uint32_t>(block[index * 4 + 1]) << 16) |
                      (static_cast<uint32_t>(block[index * 4 + 2]) << 8) |
                      static_cast<uint32_t>(block[index * 4 + 3]);
  }
  for (int index = 16; index < 64; ++index) {
    const uint32_t s0 = RotateRight(schedule[index - 15], 7) ^
                        RotateRight(schedule[index - 15], 18) ^
                        (schedule[index - 15] >> 3);
    const uint32_t s1 = RotateRight(schedule[index - 2], 17) ^
                        RotateRight(schedule[index - 2], 19) ^
                        (schedule[index - 2] >> 10);
    schedule[index] = schedule[index - 16] + s0 + schedule[index - 7] + s1;
  }

  uint32_t a = (*state)[0];
  uint32_t b = (*state)[1];
  uint32_t c = (*state)[2];
  uint32_t d = (*state)[3];
  uint32_t e = (*state)[4];
  uint32_t f = (*state)[5];
  uint32_t g = (*state)[6];
  uint32_t h = (*state)[7];

  for (int index = 0; index < 64; ++index) {
    const uint32_t s1 = RotateRight(e, 6) ^ RotateRight(e, 11) ^ RotateRight(e, 25);
    const uint32_t choice = (e & f) ^ ((~e) & g);
    const uint32_t temp1 = h + s1 + choice + kRoundConstants[index] + schedule[index];
    const uint32_t s0 = RotateRight(a, 2) ^ RotateRight(a, 13) ^ RotateRight(a, 22);
    const uint32_t majority = (a & b) ^ (a & c) ^ (b & c);
    const uint32_t temp2 = s0 + majority;
    h = g;
    g = f;
    f = e;
    e = d + temp1;
    d = c;
    c = b;
    b = a;
    a = temp1 + temp2;
  }

  (*state)[0] += a;
  (*state)[1] += b;
  (*state)[2] += c;
  (*state)[3] += d;
  (*state)[4] += e;
  (*state)[5] += f;
  (*state)[6] += g;
  (*state)[7] += h;
}

std::string ToHex(const std::array<uint32_t, 8>& state) {
  static const char* kHex = "0123456789abcdef";
  std::string out;
  out.reserve(64);
  for (const uint32_t word : state) {
    for (int shift = 28; shift >= 0; shift -= 4) {
      out.push_back(kHex[(word >> shift) & 0xf]);
    }
  }
  return out;
}

}  // namespace

std::string Sha256Hex(const std::string& data) {
  return Sha256Hex(reinterpret_cast<const uint8_t*>(data.data()), data.size());
}

std::string Sha256Hex(const uint8_t* data, std::size_t length) {
  Sha256 hasher;
  hasher.Update(data, length);
  return hasher.FinalHex();
}

Sha256::Sha256()
    : state_{0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f,
             0x9b05688c, 0x1f83d9ab, 0x5be0cd19} {}

void Sha256::TransformBuffer() {
  Transform(buffer_.data(), &state_);
  buffer_size_ = 0;
}

void Sha256::Update(const uint8_t* data, std::size_t length) {
  if (data == nullptr || length == 0) {
    return;
  }
  total_bytes_ += length;
  std::size_t offset = 0;
  if (buffer_size_ != 0) {
    const std::size_t fill = 64 - buffer_size_;
    const std::size_t copy = length < fill ? length : fill;
    std::memcpy(buffer_.data() + buffer_size_, data, copy);
    buffer_size_ += copy;
    offset += copy;
    if (buffer_size_ == 64) {
      TransformBuffer();
    }
  }
  while (offset + 64 <= length) {
    Transform(data + offset, &state_);
    offset += 64;
  }
  if (offset < length) {
    buffer_size_ = length - offset;
    std::memcpy(buffer_.data(), data + offset, buffer_size_);
  }
}

void Sha256::Update(const std::string& data) {
  Update(reinterpret_cast<const uint8_t*>(data.data()), data.size());
}

std::string Sha256::FinalHex() {
  if (finalized_) {
    return ToHex(state_);
  }
  const uint64_t bit_length = total_bytes_ * 8;
  buffer_[buffer_size_++] = 0x80;
  if (buffer_size_ > 56) {
    std::memset(buffer_.data() + buffer_size_, 0, 64 - buffer_size_);
    TransformBuffer();
  }
  std::memset(buffer_.data() + buffer_size_, 0, 56 - buffer_size_);
  for (int shift = 56; shift >= 0; shift -= 8) {
    buffer_[56 + (7 - shift / 8)] =
        static_cast<uint8_t>((bit_length >> shift) & 0xff);
  }
  TransformBuffer();
  finalized_ = true;
  return ToHex(state_);
}

}  // namespace aquascope::crypto