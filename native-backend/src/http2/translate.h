#ifndef AQUASCOPE_HTTP2_TRANSLATE_H
#define AQUASCOPE_HTTP2_TRANSLATE_H

#include <string>
#include <vector>

#include "../http1/parser.h"
#include "hpack.h"

namespace aquascope::http2 {

bool FromH2Request(const std::vector<HpackHeader>& headers,
                   http1::RequestHead* out, std::string* error);
std::vector<HpackHeader> FromH1Request(const http1::RequestHead& head,
                                       const std::string& scheme,
                                       const std::string& authority);

bool FromH2Response(const std::vector<HpackHeader>& headers,
                    http1::ResponseHead* out, std::string* error);
std::vector<HpackHeader> FromH1Response(const http1::ResponseHead& head);

}  // namespace aquascope::http2

#endif