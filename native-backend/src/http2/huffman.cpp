#include "huffman.h"

#include "huffman_table.generated.h"

#include <cstdint>
#include <vector>

namespace aquascope::http2 {
namespace {

struct Node {
  int child[2] = {-1, -1};
  int symbol = -1;
};

const std::vector<Node>& Tree() {
  static const std::vector<Node> tree = [] {
    std::vector<Node> nodes(1);
    for (int symbol = 0; symbol < 257; ++symbol) {
      const HuffmanCodeEntry entry = kHuffmanCodes[symbol];
      int node = 0;
      for (int bit = entry.bits - 1; bit >= 0; --bit) {
        const int value = static_cast<int>((entry.code >> bit) & 1u);
        if (nodes[node].child[value] < 0) {
          nodes[node].child[value] = static_cast<int>(nodes.size());
          nodes.emplace_back();
        }
        node = nodes[node].child[value];
      }
      nodes[node].symbol = symbol;
    }
    return nodes;
  }();
  return tree;
}

}  // namespace

bool HuffmanDecode(const std::string& input, std::string* out,
                   std::string* error) {
  if (out == nullptr) {
    return false;
  }
  const auto& tree = Tree();
  int node = 0;
  int pending_bits = 0;
  bool all_ones = true;
  for (const unsigned char byte : input) {
    for (int bit = 7; bit >= 0; --bit) {
      const int value = static_cast<int>((byte >> bit) & 1u);
      if (node == 0) {
        pending_bits = 0;
        all_ones = true;
      }
      ++pending_bits;
      if (value == 0) {
        all_ones = false;
      }
      const int next = tree[node].child[value];
      if (next < 0) {
        *error = "huffman_invalid_code";
        return false;
      }
      node = next;
      if (tree[node].symbol >= 0) {
        if (tree[node].symbol == 256) {
          *error = "huffman_eos";
          return false;
        }
        out->push_back(static_cast<char>(tree[node].symbol));
        node = 0;
        pending_bits = 0;
        all_ones = true;
      }
    }
  }
  if (node != 0 && (pending_bits > 7 || !all_ones)) {
    *error = "huffman_invalid_padding";
    return false;
  }
  return true;
}

std::string HuffmanEncode(const std::string& input) {
  std::string out;
  uint64_t accumulator = 0;
  int bits = 0;
  for (const unsigned char byte : input) {
    const HuffmanCodeEntry entry = kHuffmanCodes[byte];
    accumulator = (accumulator << entry.bits) | entry.code;
    bits += entry.bits;
    while (bits >= 8) {
      bits -= 8;
      out.push_back(static_cast<char>((accumulator >> bits) & 0xff));
    }
    if (bits > 0) {
      accumulator &= (static_cast<uint64_t>(1) << bits) - 1;
    } else {
      accumulator = 0;
    }
  }
  if (bits > 0) {
    accumulator = (accumulator << (8 - bits)) | ((1u << (8 - bits)) - 1u);
    out.push_back(static_cast<char>(accumulator & 0xff));
  }
  return out;
}

}  // namespace aquascope::http2