#ifndef AQUASCOPE_INTERCEPTORS_RULE_CRUD_H
#define AQUASCOPE_INTERCEPTORS_RULE_CRUD_H

#include <cstddef>
#include <functional>
#include <string>
#include <vector>

#include "../storage/json_value.h"

namespace aquascope::interceptors {

struct CrudIssue {
  std::size_t index = 0;
  std::string code;
  std::string detail;
};

struct CrudResult {
  bool ok = false;
  std::string error;
  std::size_t applied = 0;
  std::vector<CrudIssue> issues;
};

class RuleCrud {
 public:
  using Writer = std::function<bool(const json::Value&)>;

  RuleCrud(json::Value document, std::string items_key,
           std::vector<std::string> required_fields, Writer writer);

  CrudResult Create(json::Value item);
  CrudResult Update(std::size_t index, json::Value item);
  CrudResult Delete(std::size_t index);
  CrudResult SetEnabled(std::size_t index, bool enabled);
  CrudResult Move(std::size_t from, std::size_t to);
  CrudResult Import(const json::Value& imported);
  std::string Export() const;

  const json::Value& Document() const { return document_; }
  std::size_t Size() const;

 private:
  bool ValidateItem(const json::Value& item, std::string* error) const;
  CrudResult Commit(const json::Value& candidate);

  json::Value document_;
  std::string items_key_;
  std::vector<std::string> required_;
  Writer writer_;
};

}  // namespace aquascope::interceptors

#endif