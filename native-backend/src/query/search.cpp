#include "search.h"

#include <algorithm>
#include <cctype>
#include <functional>
#include <regex>

namespace aquascope::query {
namespace {

std::string Lower(std::string value) {
  for (char& ch : value) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return value;
}

bool Contains(const std::string& text, const std::string& pattern,
              bool case_sensitive) {
  if (pattern.empty()) {
    return true;
  }
  if (case_sensitive) {
    return text.find(pattern) != std::string::npos;
  }
  return Lower(text).find(Lower(pattern)) != std::string::npos;
}

std::function<bool(const std::string&)> BuildMatcher(const SearchQuery& query) {
  if (query.keyword.empty()) {
    return [](const std::string&) { return true; };
  }
  if (query.regex) {
    try {
      const std::regex expression(
          query.keyword, std::regex::ECMAScript |
                             (query.case_sensitive
                                  ? std::regex::flag_type{}
                                  : std::regex::flag_type(std::regex::icase)));
      return [expression](const std::string& text) {
        return std::regex_search(text, expression);
      };
    } catch (const std::regex_error&) {
      return [](const std::string&) { return false; };
    }
  }
  const std::string pattern = query.keyword;
  const bool case_sensitive = query.case_sensitive;
  return [pattern, case_sensitive](const std::string& text) {
    return Contains(text, pattern, case_sensitive);
  };
}

bool AnyHeader(const std::vector<aquascope::http1::Header>& headers,
               const std::function<bool(const std::string&)>& matches) {
  for (const auto& header : headers) {
    if (matches(header.name) || matches(header.value)) {
      return true;
    }
  }
  return false;
}

bool AnyFrame(const std::vector<std::string>& frames,
              const std::function<bool(const std::string&)>& matches) {
  for (const auto& frame : frames) {
    if (matches(frame)) {
      return true;
    }
  }
  return false;
}

bool HasToken(const std::vector<std::string>& tokens, const std::string& token) {
  for (const auto& item : tokens) {
    if (Lower(item) == Lower(token)) {
      return true;
    }
  }
  return false;
}

bool MatchProtocol(const SearchDocument& document,
                   const std::string& protocol) {
  const std::string lowered = Lower(protocol);
  const std::string doc_protocol = Lower(document.protocol);
  if (lowered == "http") {
    return document.url.rfind("http://", 0) == 0;
  }
  if (lowered == "https") {
    return document.url.rfind("https://", 0) == 0;
  }
  if (lowered == "ws") {
    return doc_protocol == "ws" || doc_protocol == "websocket";
  }
  if (lowered == "sse") {
    return doc_protocol == "sse";
  }
  if (lowered == "http1") {
    return doc_protocol == "http/1.1" || doc_protocol == "http1";
  }
  if (lowered == "h2") {
    return doc_protocol == "http/2" || doc_protocol == "h2";
  }
  return false;
}

bool KeywordFieldMatches(
    const SearchDocument& document, SearchField field,
    const std::function<bool(const std::string&)>& matches,
    bool include_frames) {
  switch (field) {
    case SearchField::kUrl:
      return matches(document.url);
    case SearchField::kMethod:
      return matches(document.method);
    case SearchField::kResponseContentType:
      return matches(document.response_content_type);
    case SearchField::kRequestHeader:
      return AnyHeader(document.request_headers, matches);
    case SearchField::kResponseHeader:
      return AnyHeader(document.response_headers, matches);
    case SearchField::kRequestBody:
      return matches(document.request_body) ||
             (include_frames && AnyFrame(document.request_frames, matches));
    case SearchField::kResponseBody:
      return matches(document.response_body) ||
             (include_frames && AnyFrame(document.response_frames, matches));
    default:
      return false;
  }
}

bool Matches(const SearchDocument& document, const SearchQuery& query,
             const std::function<bool(const std::string&)>& matcher,
             bool include_frames) {
  const bool has_filters =
      !query.keyword.empty() || !query.method.empty() ||
      !query.request_content_type.empty() ||
      !query.response_content_types.empty() || query.status_from >= 0 ||
      query.status_to >= 0 || query.duration_from >= 0 ||
      query.duration_to >= 0 || !query.protocols.empty();
  if (!has_filters) {
    return true;
  }
  if (!query.method.empty() && query.method != document.method) {
    return false;
  }
  if (!query.request_content_type.empty() &&
      query.request_content_type != document.request_content_type) {
    return false;
  }
  if (!query.response_content_types.empty()) {
    bool found = false;
    for (const auto& type : query.response_content_types) {
      if (type == document.response_content_type) {
        found = true;
        break;
      }
    }
    if (!found) {
      return false;
    }
  }
  if ((query.status_from >= 0 || query.status_to >= 0) && document.status != 0) {
    if (query.status_from >= 0 && document.status < query.status_from) {
      return false;
    }
    if (query.status_to >= 0 && document.status > query.status_to) {
      return false;
    }
  }
  if ((query.duration_from >= 0 || query.duration_to >= 0) &&
      document.status != 0) {
    if (query.duration_from >= 0 && document.duration_ms < query.duration_from) {
      return false;
    }
    if (query.duration_to >= 0 && document.duration_ms > query.duration_to) {
      return false;
    }
  }
  if (!query.protocols.empty()) {
    bool matched = false;
    for (const auto& protocol : query.protocols) {
      if (MatchProtocol(document, protocol)) {
        matched = true;
        break;
      }
    }
    if (!matched) {
      return false;
    }
  }
  if (query.keyword.empty() || query.fields.empty()) {
    return true;
  }
  for (const SearchField field : query.fields) {
    if (KeywordFieldMatches(document, field, matcher, include_frames)) {
      return true;
    }
  }
  return false;
}

SearchHit ToHit(const SearchDocument& document) {
  SearchHit hit;
  hit.record_id = document.record_id;
  hit.active_id = document.active_id;
  hit.archive_id = document.archive_id;
  hit.original_id = document.original_id;
  hit.export_id = document.export_id;
  hit.method = document.method;
  hit.url = document.url;
  hit.status = document.status;
  hit.duration_ms = document.duration_ms;
  hit.started_ms = document.started_ms;
  return hit;
}

bool Less(const SearchDocument& left, const SearchDocument& right,
          SearchSort sort) {
  switch (sort) {
    case SearchSort::kStarted:
      return left.started_ms < right.started_ms;
    case SearchSort::kDuration:
      return left.duration_ms < right.duration_ms;
    case SearchSort::kStatus:
      return left.status < right.status;
    case SearchSort::kMethod:
      return left.method < right.method;
    case SearchSort::kUrl:
      return left.url < right.url;
    default:
      return false;
  }
}

}  // namespace

const char* SearchFieldString(SearchField field) {
  switch (field) {
    case SearchField::kUrl:
      return "url";
    case SearchField::kMethod:
      return "method";
    case SearchField::kResponseContentType:
      return "responseContentType";
    case SearchField::kRequestHeader:
      return "requestHeader";
    case SearchField::kRequestBody:
      return "requestBody";
    case SearchField::kResponseHeader:
      return "responseHeader";
    case SearchField::kResponseBody:
      return "responseBody";
    default:
      return "unknown";
  }
}

const char* SearchSortString(SearchSort sort) {
  switch (sort) {
    case SearchSort::kNone:
      return "none";
    case SearchSort::kStarted:
      return "started";
    case SearchSort::kDuration:
      return "duration";
    case SearchSort::kStatus:
      return "status";
    case SearchSort::kMethod:
      return "method";
    case SearchSort::kUrl:
      return "url";
    default:
      return "unknown";
  }
}

SearchResult Search(const std::vector<SearchDocument>& documents,
                    const SearchQuery& query, int64_t now_ms) {
  SearchResult result;
  const std::function<bool(const std::string&)> matcher =
      BuildMatcher(query);
  const bool include_frames = HasToken(query.protocols, "ws");
  std::vector<const SearchDocument*> matched;
  matched.reserve(documents.size());

  for (const SearchDocument& document : documents) {
    if (query.timeout_ms > 0 && query.start_ms > 0 &&
        now_ms - query.start_ms > query.timeout_ms) {
      result.ok = false;
      result.timed_out = true;
      result.error = "search_timeout";
      result.has_more = true;
      break;
    }
    ++result.scanned;
    if (Matches(document, query, matcher, include_frames)) {
      matched.push_back(&document);
    }
  }

  result.total = static_cast<uint32_t>(matched.size());
  if (query.sort != SearchSort::kNone) {
    std::stable_sort(matched.begin(), matched.end(),
                     [&query](const SearchDocument* left,
                              const SearchDocument* right) {
                       if (Less(*left, *right, query.sort)) {
                         return !query.descending;
                       }
                       if (Less(*right, *left, query.sort)) {
                         return query.descending;
                       }
                       return false;
                     });
  }
  if (query.offset < matched.size() && query.limit > 0) {
    const std::size_t end =
        std::min(matched.size(), static_cast<std::size_t>(query.offset) +
                                     query.limit);
    result.hits.reserve(end - query.offset);
    for (std::size_t position = query.offset; position < end; ++position) {
      result.hits.push_back(ToHit(*matched[position]));
    }
    result.has_more = result.has_more || end < matched.size();
  }
  return result;
}

}  // namespace aquascope::query