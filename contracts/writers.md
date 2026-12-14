# Native writers inventory

| group | root | native owner |
| --- | --- | --- |
| config | ProxyConfigRoot | ConfigStore / TransactionStore |
| rules | SupportRoot / ProxyConfigRoot | RuleStore / TransactionStore |
| certs | SupportRoot | CertStore / ClientCertStore |
| prefs | compatible preference encoding | LegacyPreferenceAdapter / PreferenceStore |
| history | SupportRoot | HistoryCoordinator |
| favorites | SupportRoot | FavoriteStore |
| remote | SupportRoot | RemoteService / PreferenceStore |
| mcp | SupportRoot | McpService / PreferenceStore |

Timer and delayed commits must drain through the write coordinator; this inventory lists possible writes, not production integration proof.

## Native write sites

- `native-backend/src/capture/body_store.cpp:322` return storage::AtomicWriteFile(path, json::Serialize(root), false).ok();
- `native-backend/src/capture/body_store.cpp:325` BodyStatus BodyStore::Flush(uint64_t body_id) {
- `native-backend/src/capture/body_store.h:57` BodyStatus Flush(uint64_t body_id);
- `native-backend/src/capture/favorites.cpp:370` const storage::AtomicResult written = storage::AtomicWriteFile(
- `native-backend/src/capture/materialize.cpp:27` bool WriteFileAtomic(const std::string& path, const std::string& content,
- `native-backend/src/capture/materialize.cpp:186` return WriteFileAtomic(GenerationPath(), generation, error);
- `native-backend/src/capture/materialize.cpp:270` if (!WriteFileAtomic(IndexPath(), json::Serialize(array), error)) {
- `native-backend/src/capture/materialize.cpp:403` if (!WriteFileAtomic(target, content, error)) {
- `native-backend/src/capture/materialize.cpp:464` if (!WriteFileAtomic(TombstonePath(path), json::Serialize(tombstone),
- `native-backend/src/runtime/capture_session.cpp:204` bodies_->Flush(body);
- `native-backend/src/runtime/capture_session.cpp:240` bodies_->Flush(request_body);
- `native-backend/src/runtime/capture_session.cpp:247` bodies_->Flush(response_body);
- `native-backend/src/runtime/certificate_editor.cpp:124` if (material.cert_pem.empty() || !storage::AtomicWriteFile(path, material.cert_pem, false).ok()) throw std::runtime_error("ca_export_write_f
- `native-backend/src/runtime/editor.cpp:1031` if (!storage::AtomicWriteFile(root_ + "/" + file,
- `native-backend/src/runtime/native_backend.cpp:267` return storage::AtomicWriteFile(root_ + "/exports/" + name, data, false)
- `native-backend/src/runtime/native_backend.cpp:879` if (!storage::AtomicWriteFile(root_ + "/.aquascope/config.cnf",
- `native-backend/src/runtime/native_backend.cpp:1155` if (!storage::AtomicWriteFile(root_ + "/ui_config.json", serialized, false)
- `native-backend/src/runtime/write_coordinator.cpp:87` return WriteFile(file, content.data(), static_cast<DWORD>(content.size()),
- `native-backend/src/runtime/write_coordinator.cpp:160` storage::AtomicWriteFile(EpochPath(group), std::to_string(epoch), false);
- `native-backend/src/runtime/write_coordinator.cpp:315` return storage::AtomicWriteFile(OwnerPath(), json::Serialize(marker), false)
- `native-backend/src/storage/atomic_file.cpp:76` AtomicResult AtomicWriteFile(const std::string& path, const std::string& content,
- `native-backend/src/storage/atomic_file.h:24` AtomicResult AtomicWriteFile(const std::string& path, const std::string& content,
- `native-backend/src/storage/transaction_store.cpp:122` return AtomicWriteFile(Join(tx_dir, "journal.json"), json::Serialize(root), false)
- `native-backend/src/storage/transaction_store.cpp:266` AtomicWriteFile(entry.staging, entries[index].content, false);
- `native-backend/src/tls/cert_authority.cpp:328` if (!storage::AtomicWriteFile(cert_path, cert_pem, false).ok() ||
- `native-backend/src/tls/cert_authority.cpp:329` !storage::AtomicWriteFile(key_path, key_pem, false).ok()) {
- `ohos/entry/src/main/ets/backend/storage/AtomicFile.ets:9` fs.writeSync(file.fd, content);
- `ohos/entry/src/main/ets/backend/storage/LegacyPreferenceAdapter.ets:71` this.put(this.physical(logical), value);
- `ohos/entry/src/main/ets/backend/storage/LegacyPreferenceAdapter.ets:75` this.put(this.physical(logical), value);
- `ohos/entry/src/main/ets/backend/storage/LegacyPreferenceAdapter.ets:79` this.put(this.physical(logical), value);
- `ohos/entry/src/main/ets/backend/storage/LegacyPreferenceAdapter.ets:85` this.put(this.physical(logical), encoded);
