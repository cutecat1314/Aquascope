#ifndef AQUASCOPE_HTTP2_HUFFMAN_H
#define AQUASCOPE_HTTP2_HUFFMAN_H

#include <string>

namespace aquascope::http2 {

bool HuffmanDecode(const std::string& input, std::string* out,
                   std::string* error);
std::string HuffmanEncode(const std::string& input);

}  // namespace aquascope::http2

#endif