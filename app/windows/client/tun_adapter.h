#ifndef FREELY_TUN_ADAPTER_H
#define FREELY_TUN_ADAPTER_H

#include <winsock2.h>
#include <windows.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netioapi.h>

#include <string>

namespace freely::client {

bool TunAdapterAbsent(const GUID& guid, const std::wstring& name);
bool CreateOwnedTunAdapter(HMODULE library, const GUID& guid, const std::wstring& name,
                           void** adapter, NET_LUID* luid);
bool CloseOwnedTunAdapter(HMODULE library, void** adapter, const GUID& guid);
bool RecoverOwnedTunAdapter(const GUID& guid, NET_LUID luid, const std::wstring& name);

}

#endif
