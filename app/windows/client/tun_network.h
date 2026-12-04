#ifndef FREELY_TUN_NETWORK_H
#define FREELY_TUN_NETWORK_H

#include <winsock2.h>
#include <windows.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netioapi.h>

#include <functional>
#include <string>
#include <vector>

namespace freely::client {

enum class TunNetworkError { none, aborted, invalid_policy, permission, conflict, unavailable, verification };

struct TunNetworkPlan {
  GUID adapter_guid{};
  NET_LUID adapter_luid{};
  std::wstring adapter_name;
  std::wstring original_dns;
  std::wstring original_dns_v6;
  std::wstring owned_dns = L"1.1.1.1";
  std::wstring owned_dns_v6 = L"2606:4700:4700::1111";
  std::vector<MIB_IPFORWARD_ROW2> routes;
  std::vector<MIB_UNICASTIPADDRESS_ROW> addresses;
};

TunNetworkError PrepareTunNetwork(const GUID& owned_adapter, NET_LUID luid,
                                 const std::wstring& expected_name,
                                 const std::string& endpoint,
                                 uint64_t physical_luid, TunNetworkPlan* plan);
TunNetworkError ApplyTunNetwork(const TunNetworkPlan& plan,
                               const std::function<bool()>& before_write);
TunNetworkError VerifyTunNetwork(const TunNetworkPlan& plan);
TunNetworkError RestoreTunNetwork(const TunNetworkPlan& plan);

}

#endif
