#ifndef FREELY_CLIENT_CONTRACT_H
#define FREELY_CLIENT_CONTRACT_H

#include <cstdint>
#include <map>
#include <string>
#include <vector>

namespace freely::client {

inline constexpr wchar_t kClientOwnershipMutexName[] = L"Global\\FreelyClientSession";

enum class JsonKind { null_value, boolean, integer, string, array, object };

struct JsonValue {
  JsonKind kind = JsonKind::null_value;
  bool boolean = false;
  int64_t integer = 0;
  std::string string;
  std::vector<JsonValue> array;
  std::map<std::string, JsonValue> object;

  const JsonValue* Get(const std::string& key) const;
};

struct ConnectRequest {
  std::string session_id;
  std::string mode;
  std::string configuration;
  int32_t proxy_port = 0;
};

struct SafeNativeReply {
  std::string state = "disconnected";
  std::string session_id;
  std::string mode;
  std::string error;
  bool runtime_alive = false;
  bool integration_ready = false;
  bool traffic_verified = false;
  bool cleanup_verified = true;
  bool recovery_required = false;
};

bool ParseJson(const std::string& input, JsonValue* result);
bool IsSessionId(const std::string& input);
bool ValidateConnectRequest(const ConnectRequest& request);

struct ProxySnapshot {
  uint32_t flags = 0;
  bool proxy_present = false;
  std::wstring proxy;
  bool bypass_present = false;
  std::wstring bypass;
  bool pac_present = false;
  std::wstring pac;

  bool operator==(const ProxySnapshot& other) const;
  bool operator!=(const ProxySnapshot& other) const;
};

struct ProxyRegistryValue {
  std::wstring name;
  bool present = false;
  uint32_t type = 0;
  std::vector<uint8_t> bytes;

  bool operator==(const ProxyRegistryValue& other) const;
};

struct WindowsProxySnapshot {
  ProxySnapshot settings;
  std::vector<ProxyRegistryValue> registry;

  bool operator==(const WindowsProxySnapshot& other) const;
};

WindowsProxySnapshot ProxyWriteIntent(const WindowsProxySnapshot& original,
                                      uint16_t port);
bool ProxyIntentMatches(const WindowsProxySnapshot& original,
                        const WindowsProxySnapshot& intended,
                        const WindowsProxySnapshot& current);
bool ProxyRestoreIntentMatches(const WindowsProxySnapshot& original,
                               const WindowsProxySnapshot& owned,
                               const WindowsProxySnapshot& current);
bool ProxyJournalTransition(const std::string& current, const std::string& next);

enum class RestoreDecision { already_restored, restore_owned, external_drift };

RestoreDecision DecideProxyRestore(const ProxySnapshot& original,
                                  const ProxySnapshot& owned,
                                  const ProxySnapshot& current);
ProxySnapshot OwnedProxySnapshot(uint16_t port);

}

#endif
