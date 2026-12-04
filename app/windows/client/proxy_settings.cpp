#include "proxy_settings.h"

#include <wininet.h>

#include <array>
#include <utility>

namespace freely::client {
namespace {

constexpr wchar_t kInternetSettings[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings";

struct ScopedKey {
  HKEY key = nullptr;
  ~ScopedKey() { if (key != nullptr) RegCloseKey(key); }
};

bool Notify() {
  return InternetSetOptionW(nullptr, INTERNET_OPTION_SETTINGS_CHANGED, nullptr, 0) &&
         InternetSetOptionW(nullptr, INTERNET_OPTION_REFRESH, nullptr, 0);
}

bool QueryOptions(ProxySnapshot* snapshot) {
  INTERNET_PER_CONN_OPTIONW options[4]{};
  options[0].dwOption = INTERNET_PER_CONN_FLAGS_UI;
  options[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  options[2].dwOption = INTERNET_PER_CONN_PROXY_BYPASS;
  options[3].dwOption = INTERNET_PER_CONN_AUTOCONFIG_URL;
  INTERNET_PER_CONN_OPTION_LISTW list{};
  list.dwSize = sizeof(list);
  list.dwOptionCount = 4;
  list.pOptions = options;
  DWORD size = sizeof(list);
  bool success =
      InternetQueryOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION, &list,
                           &size) != FALSE;
  if (!success) {
    for (size_t index = 1; index < 4; ++index) {
      if (options[index].Value.pszValue != nullptr) GlobalFree(options[index].Value.pszValue);
      options[index].Value.pszValue = nullptr;
    }
    options[0].dwOption = INTERNET_PER_CONN_FLAGS;
    size = sizeof(list);
    success = InternetQueryOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION,
                                   &list, &size) != FALSE;
  }
  if (success) {
    snapshot->flags = options[0].Value.dwValue;
    snapshot->proxy_present = options[1].Value.pszValue != nullptr;
    snapshot->bypass_present = options[2].Value.pszValue != nullptr;
    snapshot->pac_present = options[3].Value.pszValue != nullptr;
    if (snapshot->proxy_present) snapshot->proxy = options[1].Value.pszValue;
    if (snapshot->bypass_present) snapshot->bypass = options[2].Value.pszValue;
    if (snapshot->pac_present) snapshot->pac = options[3].Value.pszValue;
  }
  for (size_t index = 1; index < 4; ++index) {
    if (options[index].Value.pszValue != nullptr) {
      GlobalFree(options[index].Value.pszValue);
    }
  }
  snapshot->proxy_present = !snapshot->proxy.empty();
  snapshot->bypass_present = !snapshot->bypass.empty();
  snapshot->pac_present = !snapshot->pac.empty();
  return success;
}

bool SetOptions(const ProxySnapshot& snapshot) {
  INTERNET_PER_CONN_OPTIONW options[4]{};
  options[0].dwOption = INTERNET_PER_CONN_FLAGS;
  options[0].Value.dwValue = snapshot.flags;
  options[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  options[1].Value.pszValue = snapshot.proxy_present
      ? const_cast<wchar_t*>(snapshot.proxy.c_str()) : nullptr;
  options[2].dwOption = INTERNET_PER_CONN_PROXY_BYPASS;
  options[2].Value.pszValue = snapshot.bypass_present
      ? const_cast<wchar_t*>(snapshot.bypass.c_str()) : nullptr;
  options[3].dwOption = INTERNET_PER_CONN_AUTOCONFIG_URL;
  options[3].Value.pszValue = snapshot.pac_present
      ? const_cast<wchar_t*>(snapshot.pac.c_str()) : nullptr;
  INTERNET_PER_CONN_OPTION_LISTW list{};
  list.dwSize = sizeof(list);
  list.dwOptionCount = 4;
  list.pOptions = options;
  return InternetSetOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION, &list,
                            sizeof(list)) && Notify();
}

bool ReadRegistry(ProxyRegistryValue* value) {
  ScopedKey key;
  const LONG opened = RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettings, 0, KEY_QUERY_VALUE, &key.key);
  if (opened == ERROR_FILE_NOT_FOUND) return true;
  if (opened != ERROR_SUCCESS) return false;
  DWORD type = 0;
  DWORD length = 0;
  LONG status = RegQueryValueExW(key.key, value->name.c_str(), nullptr, &type,
                               nullptr, &length);
  if (status == ERROR_FILE_NOT_FOUND) return true;
  if (status != ERROR_SUCCESS || length > 65536) return false;
  value->bytes.resize(length);
  status = RegQueryValueExW(key.key, value->name.c_str(), nullptr, &type,
                           value->bytes.data(), &length);
  if (status != ERROR_SUCCESS || length != value->bytes.size()) return false;
  value->type = type;
  value->present = true;
  return true;
}

bool RestoreRegistry(const ProxyRegistryValue& value) {
  ScopedKey key;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettings, 0, KEY_SET_VALUE, &key.key) !=
      ERROR_SUCCESS) return false;
  if (!value.present) {
    const LONG status = RegDeleteValueW(key.key, value.name.c_str());
    return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
  }
  return RegSetValueExW(key.key, value.name.c_str(), 0, value.type,
                        value.bytes.data(), static_cast<DWORD>(value.bytes.size())) ==
         ERROR_SUCCESS;
}

bool OptionsEquivalent(const ProxySnapshot& first, const ProxySnapshot& second) {
  return first.flags == second.flags && first.proxy == second.proxy &&
         first.bypass == second.bypass && first.pac == second.pac;
}

}

ProxySettingsError QueryWindowsProxy(WindowsProxySnapshot* result) {
  if (result == nullptr) return ProxySettingsError::unavailable;
  WindowsProxySnapshot snapshot;
  if (!QueryOptions(&snapshot.settings)) return ProxySettingsError::unavailable;
  constexpr std::array<const wchar_t*, 5> names{
      L"ProxyEnable", L"ProxyServer", L"ProxyOverride", L"AutoConfigURL",
      L"AutoDetect"};
  for (const auto* name : names) {
    ProxyRegistryValue value;
    value.name = name;
    if (!ReadRegistry(&value)) return ProxySettingsError::unavailable;
    snapshot.registry.push_back(std::move(value));
  }
  *result = std::move(snapshot);
  return ProxySettingsError::none;
}

ProxySettingsError ActivateWindowsProxy(
    const WindowsProxySnapshot& original, uint16_t port,
    const std::function<bool(const WindowsProxySnapshot&)>& before_write,
    WindowsProxySnapshot* owned) {
  WindowsProxySnapshot current;
  if (owned == nullptr || port < 1024 ||
      QueryWindowsProxy(&current) != ProxySettingsError::none) {
    return ProxySettingsError::unavailable;
  }
  if (!(current == original)) return ProxySettingsError::drift;
  const auto expected = OwnedProxySnapshot(port);
  const auto intent = ProxyWriteIntent(original, port);
  if (!before_write(intent)) return ProxySettingsError::unavailable;
  if (!SetOptions(expected)) return ProxySettingsError::permission;
  if (QueryWindowsProxy(owned) != ProxySettingsError::none ||
      !OptionsEquivalent(owned->settings, expected)) {
    return ProxySettingsError::verification;
  }
  return ProxySettingsError::none;
}

ProxySettingsError RestoreWindowsProxy(const WindowsProxySnapshot& original,
                                      const WindowsProxySnapshot& owned,
                                      bool allow_write_intent,
                                      bool allow_restore_intent,
                                      const std::function<bool()>& before_restore) {
  WindowsProxySnapshot current;
  if (QueryWindowsProxy(&current) != ProxySettingsError::none) {
    return ProxySettingsError::unavailable;
  }
  if (current == original) return ProxySettingsError::none;
  if (!(current == owned) &&
      !(allow_write_intent && ProxyIntentMatches(original, owned, current)) &&
      !(allow_restore_intent && ProxyRestoreIntentMatches(original, owned, current))) {
    return ProxySettingsError::drift;
  }
  if (!before_restore || !before_restore()) return ProxySettingsError::unavailable;
  if (!SetOptions(original.settings)) return ProxySettingsError::permission;
  for (const auto& value : original.registry) {
    if (QueryWindowsProxy(&current) != ProxySettingsError::none) return ProxySettingsError::unavailable;
    if (!ProxyRestoreIntentMatches(original, owned, current)) return ProxySettingsError::drift;
    if (!RestoreRegistry(value)) return ProxySettingsError::permission;
  }
  if (!Notify() || QueryWindowsProxy(&current) != ProxySettingsError::none ||
      !(current == original)) return ProxySettingsError::verification;
  return ProxySettingsError::none;
}

}
