#ifndef AQUASCOPE_STREAMS_SHA1_H
#define AQUASCOPE_STREAMS_SHA1_H

#include <cstddef>
#include <cstdint>
#include <string>

namespace aquascope::streams {

std::string Sha1Hex(const std::string& data);
std::string Sha1Raw(const std::string& data);

}  // namespace aquascope::streams

#endif