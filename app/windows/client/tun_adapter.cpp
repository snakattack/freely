#include "tun_adapter.h"
#include "tun_contract.h"

#include <objbase.h>
#include <setupapi.h>
#include <devguid.h>

#include <array>
#include <vector>

namespace freely::client {
namespace {

using Create = void* (WINAPI*)(const wchar_t*, const wchar_t*, const GUID*);
using Close = void (WINAPI*)(void*);
using Luid = void (WINAPI*)(void*, NET_LUID*);

bool AdapterIdentity(const GUID& guid, NET_LUID luid, const std::wstring& name) {
  GUID actual{};
  MIB_IF_ROW2 row{};
  row.InterfaceLuid = luid;
  return luid.Value != 0 && ConvertInterfaceLuidToGuid(&luid, &actual) == NO_ERROR &&
      InlineIsEqualGUID(actual, guid) && GetIfEntry2(&row) == NO_ERROR && name == row.Alias &&
      row.Type == IF_TYPE_PROP_VIRTUAL;
}

}

bool TunAdapterAbsent(const GUID& guid, const std::wstring& name) {
  NET_LUID by_guid{}; NET_LUID by_name{};
  const DWORD guid_status = ConvertInterfaceGuidToLuid(&guid, &by_guid);
  const DWORD name_status = ConvertInterfaceAliasToLuid(name.c_str(), &by_name);
  return (guid_status == ERROR_FILE_NOT_FOUND || guid_status == ERROR_NOT_FOUND) &&
      (name_status == ERROR_FILE_NOT_FOUND || name_status == ERROR_NOT_FOUND);
}

bool CreateOwnedTunAdapter(HMODULE library, const GUID& guid, const std::wstring& name,
                           void** adapter, NET_LUID* luid) {
  if (library == nullptr || adapter == nullptr || luid == nullptr || !TunAdapterAbsent(guid, name)) return false;
  const auto create = reinterpret_cast<Create>(GetProcAddress(library, "WintunCreateAdapter"));
  const auto close = reinterpret_cast<Close>(GetProcAddress(library, "WintunCloseAdapter"));
  const auto get_luid = reinterpret_cast<Luid>(GetProcAddress(library, "WintunGetAdapterLUID"));
  if (create == nullptr || close == nullptr || get_luid == nullptr) return false;
  *adapter = create(name.c_str(), L"Xray", &guid);
  if (*adapter == nullptr) return false;
  get_luid(*adapter, luid);
  if (!AdapterIdentity(guid, *luid, name)) { close(*adapter); *adapter = nullptr; return false; }
  return true;
}

bool CloseOwnedTunAdapter(HMODULE library, void** adapter, const GUID& guid) {
  if (library == nullptr || adapter == nullptr || *adapter == nullptr) return false;
  const auto close = reinterpret_cast<Close>(GetProcAddress(library, "WintunCloseAdapter"));
  if (close == nullptr) return false;
  close(*adapter);
  *adapter = nullptr;
  NET_LUID remaining{};
  const DWORD status = ConvertInterfaceGuidToLuid(&guid, &remaining);
  return status == ERROR_FILE_NOT_FOUND || status == ERROR_NOT_FOUND;
}

bool RecoverOwnedTunAdapter(const GUID& guid, NET_LUID luid, const std::wstring& name) {
  if (TunAdapterAbsent(guid, name)) return true;
  NET_LUID by_guid{};
  NET_LUID by_name{};
  if (ConvertInterfaceGuidToLuid(&guid, &by_guid) != NO_ERROR ||
      ConvertInterfaceAliasToLuid(name.c_str(), &by_name) != NO_ERROR) return false;
  luid.Value = TunAdapterRecoveryLuid(luid.Value, by_guid.Value, by_name.Value);
  if (!AdapterIdentity(guid, luid, name)) return false;
  HDEVINFO devices = SetupDiGetClassDevsW(&GUID_DEVCLASS_NET, nullptr, nullptr, DIGCF_PRESENT);
  if (devices == INVALID_HANDLE_VALUE) return false;
  bool removed = false;
  for (DWORD index = 0;; ++index) {
    SP_DEVINFO_DATA device{};
    device.cbSize = sizeof(device);
    if (!SetupDiEnumDeviceInfo(devices, index, &device)) break;
    HKEY key = SetupDiOpenDevRegKey(devices, &device, DICS_FLAG_GLOBAL, 0, DIREG_DRV, KEY_QUERY_VALUE);
    if (key == INVALID_HANDLE_VALUE) continue;
    std::array<wchar_t, 64> instance{};
    DWORD type = 0; DWORD size = static_cast<DWORD>(instance.size() * sizeof(wchar_t));
    const LONG read = RegQueryValueExW(key, L"NetCfgInstanceId", nullptr, &type,
        reinterpret_cast<BYTE*>(instance.data()), &size);
    RegCloseKey(key);
    GUID actual{};
    if (read != ERROR_SUCCESS || type != REG_SZ || size < sizeof(wchar_t) || size > instance.size() * sizeof(wchar_t) ||
        instance[(size / sizeof(wchar_t)) - 1] != 0 || CLSIDFromString(instance.data(), &actual) != S_OK ||
        !InlineIsEqualGUID(actual, guid)) continue;
    std::array<wchar_t, 128> service{};
    size = static_cast<DWORD>(service.size() * sizeof(wchar_t));
    if (!SetupDiGetDeviceRegistryPropertyW(devices, &device, SPDRP_SERVICE, &type,
        reinterpret_cast<BYTE*>(service.data()), size, &size) || type != REG_SZ ||
        size < sizeof(wchar_t) || size > service.size() * sizeof(wchar_t) ||
        service[(size / sizeof(wchar_t)) - 1] != 0 || _wcsicmp(service.data(), L"Wintun") != 0 ||
        !AdapterIdentity(guid, luid, name)) break;
    SP_REMOVEDEVICE_PARAMS parameters{};
    parameters.ClassInstallHeader.cbSize = sizeof(SP_CLASSINSTALL_HEADER);
    parameters.ClassInstallHeader.InstallFunction = DIF_REMOVE;
    parameters.Scope = DI_REMOVEDEVICE_GLOBAL;
    removed = SetupDiSetClassInstallParamsW(devices, &device, &parameters.ClassInstallHeader, sizeof(parameters)) &&
        SetupDiCallClassInstaller(DIF_REMOVE, devices, &device);
    break;
  }
  SetupDiDestroyDeviceInfoList(devices);
  return removed && TunAdapterAbsent(guid, name);
}

}
