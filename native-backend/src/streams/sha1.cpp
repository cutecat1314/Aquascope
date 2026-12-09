#include "sha1.h"

#include <array>
#include <vector>

namespace aquascope::streams {
namespace {

inline uint32_t RotateLeft(uint32_t value, int bits) {
  return (value << bits) | (value >> (32 - bits));
}

void Transform(const uint8_t* block, std::array<uint32_t, 5>* state) {
  uint32_t schedule[80] = {0};
  for (int index = 0; index < 16; ++index) {
    schedule[index] = (static_cast<uint32_t>(block[index * 4]) << 24) |
                      (static_cast<uint32_t>(block[index * 4 + 1]) << 16) |
                      (static_cast<uint32_t>(block[index * 4 + 2]) << 8) |
                      static_cast<uint32_t>(block[index * 4 + 3]);
  }
  for (int index = 16; index < 80; ++index) {
    schedule[index] = RotateLeft(schedule[index - 3] ^ schedule[index - 8] ^
                                     schedule[index - 14] ^ schedule[index - 16],
                                 1);
  }
  uint32_t a = (*state)[0];
  uint32_t b = (*state)[1];
  uint32_t c = (*state)[2];
  uint32_t d = (*state)[3];
  uint32_t e = (*state)[4];
  for (int index = 0; index < 80; ++index) {
    uint32_t function = 0;
    uint32_t constant = 0;
    if (index < 20) {
      function = (b & c) | ((~b) & d);
      constant = 0x5a827999;
    } else if (index < 40) {
      function = b ^ c ^ d;
      constant = 0x6ed9eba1;
    } else if (index < 60) {
      function = (b & c) | (b & d) | (c & d);
      constant = 0x8f1bbcdc;
    } else {
      function = b ^ c ^ d;
      constant = 0xca62c1d6;
    }
    const uint32_t temp = RotateLeft(a, 5) + function + e + constant +
                          schedule[index];
    e = d;
    d = c;
    c = RotateLeft(b, 30);
    b = a;
    a = temp;
  }
  (*state)[0] += a;
  (*state)[1] += b;
  (*state)[2] += c;
  (*state)[3] += d;
  (*state)[4] += e;
}

}  // namespace

std::string Sha1Raw(const std::string& data) {
  std::array<uint32_t, 5> state = {0x67452301, 0xefcdab89, 0x98badcfe,
                                   0x10325476, 0xc3d2e1f0};
  std::size_t offset = 0;
  while (data.size() - offset >= 64) {
    Transform(reinterpret_cast<const uint8_t*>(data.data() + offset), &state);
    offset += 64;
  }
  std::vector<uint8_t> tail(data.begin() + static_cast<std::ptrdiff_t>(offset),
                            data.end());
  const uint64_t bit_length = static_cast<uint64_t>(data.size()) * 8;
  tail.push_back(0x80);
  while (tail.size() % 64 != 56) {
    tail.push_back(0);
  }
  for (int shift = 56; shift >= 0; shift -= 8) {
    tail.push_back(static_cast<uint8_t>((bit_length >> shift) & 0xff));
  }
  for (std::size_t index = 0; index < tail.size(); index += 64) {
    Transform(tail.data() + index, &state);
  }
  std::string out;
  out.reserve(20);
  for (const uint32_t word : state) {
    out.push_back(static_cast<char>((word >> 24) & 0xff));
    out.push_back(static_cast<char>((word >> 16) & 0xff));
    out.push_back(static_cast<char>((word >> 8) & 0xff));
    out.push_back(static_cast<char>(word & 0xff));
  }
  return out;
}

std::string Sha1Hex(const std::string& data) {
  static const char* kHex = "0123456789abcdef";
  const std::string raw = Sha1Raw(data);
  std::string out;
  for (const unsigned char byte : raw) {
    out.push_back(kHex[(byte >> 4) & 0xf]);
    out.push_back(kHex[byte & 0xf]);
  }
  return out;
}

}  // namespace aquascope::streams