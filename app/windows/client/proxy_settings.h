#ifndef FREELY_PROXY_SETTINGS_H
#define FREELY_PROXY_SETTINGS_H

#include <windows.h>

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "client_contract.h"

namespace freely::client {

enum class ProxySettingsError { none, permission, unavailable, drift, verification };

ProxySettingsError QueryWindowsProxy(WindowsProxySnapshot* result);
ProxySettingsError ActivateWindowsProxy(
    const WindowsProxySnapshot& original, uint16_t port,
    const std::function<bool(const WindowsProxySnapshot&)>& before_write,
    WindowsProxySnapshot* owned);
ProxySettingsError RestoreWindowsProxy(const WindowsProxySnapshot& original,
                                      const WindowsProxySnapshot& owned,
                                      bool allow_write_intent = false,
                                      bool allow_restore_intent = false,
                                      const std::function<bool()>& before_restore = {});

}

#endif
