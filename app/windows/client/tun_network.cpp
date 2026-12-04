#include "tun_network.h"

#include <ws2tcpip.h>

#include <array>
#include <cstring>
#include <algorithm>

namespace freely::client {
namespace {

bool SameAddress(const SOCKADDR_INET& left, const SOCKADDR_INET& right) {
  if (left.si_family != right.si_family) return false;
  if (left.si_family == AF_INET) return left.Ipv4.sin_addr.S_un.S_addr == right.Ipv4.sin_addr.S_un.S_addr;
  if (left.si_family == AF_INET6) return std::memcmp(&left.Ipv6.sin6_addr, &right.Ipv6.sin6_addr, sizeof(IN6_ADDR)) == 0;
  return false;
}

bool SameRoute(const MIB_IPFORWARD_ROW2& left, const MIB_IPFORWARD_ROW2& right) {
  return left.InterfaceLuid.Value == right.InterfaceLuid.Value &&
      left.DestinationPrefix.PrefixLength == right.DestinationPrefix.PrefixLength &&
      SameAddress(left.DestinationPrefix.Prefix, right.DestinationPrefix.Prefix) &&
      SameAddress(left.NextHop, right.NextHop) && left.Metric == right.Metric &&
      left.Protocol == right.Protocol && left.SitePrefixLength == right.SitePrefixLength;
}

bool SameUnicast(const MIB_UNICASTIPADDRESS_ROW& left, const MIB_UNICASTIPADDRESS_ROW& right) {
  return left.InterfaceLuid.Value == right.InterfaceLuid.Value && SameAddress(left.Address, right.Address) &&
      left.OnLinkPrefixLength == right.OnLinkPrefixLength && left.PrefixOrigin == right.PrefixOrigin &&
      left.SuffixOrigin == right.SuffixOrigin && left.SkipAsSource == right.SkipAsSource;
}

DWORD ReadRoute(MIB_IPFORWARD_ROW2* expected) {
  MIB_IPFORWARD_TABLE2* table = nullptr;
  const DWORD status = GetIpForwardTable2(AF_UNSPEC, &table);
  if (status != NO_ERROR) return status;
  DWORD result = table->NumEntries > 100000 ? ERROR_INVALID_DATA : ERROR_NOT_FOUND;
  if (result == ERROR_NOT_FOUND) {
    for (ULONG index = 0; index < table->NumEntries; ++index) {
      const auto& row = table->Table[index];
      if (row.InterfaceLuid.Value == expected->InterfaceLuid.Value &&
          row.DestinationPrefix.PrefixLength == expected->DestinationPrefix.PrefixLength &&
          SameAddress(row.DestinationPrefix.Prefix, expected->DestinationPrefix.Prefix) && SameAddress(row.NextHop, expected->NextHop)) {
        *expected = row; result = NO_ERROR; break;
      }
    }
  }
  FreeMibTable(table);
  return result;
}

DWORD ReadAddress(MIB_UNICASTIPADDRESS_ROW* expected) {
  MIB_UNICASTIPADDRESS_TABLE* table = nullptr;
  const DWORD status = GetUnicastIpAddressTable(AF_UNSPEC, &table);
  if (status != NO_ERROR) return status;
  DWORD result = table->NumEntries > 100000 ? ERROR_INVALID_DATA : ERROR_NOT_FOUND;
  if (result == ERROR_NOT_FOUND) {
    for (ULONG index = 0; index < table->NumEntries; ++index) {
      const auto& row = table->Table[index];
      if (row.InterfaceLuid.Value == expected->InterfaceLuid.Value && SameAddress(row.Address, expected->Address)) {
        *expected = row; result = NO_ERROR; break;
      }
    }
  }
  FreeMibTable(table);
  return result;
}

bool AbsentIdentity(const TunNetworkPlan& plan) {
  NET_LUID by_guid{}; NET_LUID by_name{}; GUID by_luid{};
  const auto absent = [](DWORD status) { return status == ERROR_NOT_FOUND || status == ERROR_FILE_NOT_FOUND; };
  return absent(ConvertInterfaceGuidToLuid(&plan.adapter_guid, &by_guid)) &&
      absent(ConvertInterfaceAliasToLuid(plan.adapter_name.c_str(), &by_name)) &&
      absent(ConvertInterfaceLuidToGuid(&plan.adapter_luid, &by_luid));
}

bool Identity(const TunNetworkPlan& plan) {
  GUID actual{};
  if (ConvertInterfaceLuidToGuid(&plan.adapter_luid, &actual) != NO_ERROR ||
      InlineIsEqualGUID(actual, plan.adapter_guid) == 0) return false;
  MIB_IF_ROW2 row{};
  row.InterfaceLuid = plan.adapter_luid;
  return GetIfEntry2(&row) == NO_ERROR && plan.adapter_name == row.Alias &&
      row.Type == IF_TYPE_PROP_VIRTUAL;
}

TunNetworkError Dns(const GUID& adapter, std::wstring* servers) {
  DNS_INTERFACE_SETTINGS settings{};
  settings.Version = DNS_INTERFACE_SETTINGS_VERSION1;
  if (GetInterfaceDnsSettings(adapter, &settings) != NO_ERROR) return TunNetworkError::unavailable;
  const bool bounded = settings.NameServer == nullptr || wcsnlen(settings.NameServer, 4097) < 4097;
  if (bounded) *servers = settings.NameServer == nullptr ? L"" : settings.NameServer;
  FreeInterfaceDnsSettings(&settings);
  return bounded ? TunNetworkError::none : TunNetworkError::invalid_policy;
}

TunNetworkError DnsV6(NET_LUID luid, std::wstring* servers) {
  ULONG size = 0;
  const ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST;
  if (GetAdaptersAddresses(AF_UNSPEC, flags, nullptr, nullptr, &size) != ERROR_BUFFER_OVERFLOW ||
      size == 0 || size > 1024 * 1024) return TunNetworkError::unavailable;
  std::vector<uint8_t> bytes(size);
  auto* adapters = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(bytes.data());
  if (GetAdaptersAddresses(AF_UNSPEC, flags, nullptr, adapters, &size) != NO_ERROR) return TunNetworkError::unavailable;
  for (auto* adapter = adapters; adapter != nullptr; adapter = adapter->Next) {
    if (adapter->Luid.Value != luid.Value) continue;
    std::vector<std::wstring> addresses;
    for (auto* dns = adapter->FirstDnsServerAddress; dns != nullptr; dns = dns->Next) {
      if (dns->Address.lpSockaddr == nullptr || dns->Address.lpSockaddr->sa_family != AF_INET6) continue;
      const auto* address = reinterpret_cast<const sockaddr_in6*>(dns->Address.lpSockaddr);
      wchar_t text[INET6_ADDRSTRLEN]{};
      if (InetNtopW(AF_INET6, &address->sin6_addr, text, INET6_ADDRSTRLEN) == nullptr) return TunNetworkError::unavailable;
      addresses.emplace_back(text);
    }
    std::sort(addresses.begin(), addresses.end());
    servers->clear();
    for (const auto& address : addresses) { if (!servers->empty()) *servers += L" "; *servers += address; }
    return TunNetworkError::none;
  }
  return TunNetworkError::conflict;
}

TunNetworkError SetDns(const GUID& adapter, const std::wstring& servers, bool ipv6 = false) {
  DNS_INTERFACE_SETTINGS settings{};
  settings.Version = DNS_INTERFACE_SETTINGS_VERSION1;
  settings.Flags = DNS_SETTING_NAMESERVER | (ipv6 ? DNS_SETTING_IPV6 : 0);
  settings.NameServer = const_cast<wchar_t*>(servers.c_str());
  const DWORD status = SetInterfaceDnsSettings(adapter, &settings);
  if (status == ERROR_ACCESS_DENIED) return TunNetworkError::permission;
  return status == NO_ERROR ? TunNetworkError::none : TunNetworkError::unavailable;
}

bool Parse(const char* address, SOCKADDR_INET* result) {
  *result = {};
  if (InetPtonA(AF_INET, address, &result->Ipv4.sin_addr) == 1) { result->si_family = AF_INET; return true; }
  if (InetPtonA(AF_INET6, address, &result->Ipv6.sin6_addr) == 1) { result->si_family = AF_INET6; return true; }
  return false;
}

}

TunNetworkError PrepareTunNetwork(const GUID& owned_adapter, NET_LUID luid,
                                 const std::wstring& expected_name,
                                 const std::string& endpoint,
                                 uint64_t physical_luid, TunNetworkPlan* plan) {
  if (plan == nullptr || luid.Value == 0 || physical_luid == 0 || luid.Value == physical_luid ||
      expected_name.empty() || expected_name.size() > 128) return TunNetworkError::invalid_policy;
  TunNetworkPlan candidate;
  candidate.adapter_guid = owned_adapter;
  candidate.adapter_luid = luid;
  candidate.adapter_name = expected_name;
  if (!Identity(candidate)) return TunNetworkError::conflict;
  SOCKADDR_INET destination{};
  if (!Parse(endpoint.c_str(), &destination)) return TunNetworkError::invalid_policy;
  NET_LUID physical{};
  physical.Value = physical_luid;
  MIB_IPFORWARD_ROW2 best{};
  SOCKADDR_INET source{};
  if (GetBestRoute2(&physical, 0, nullptr, &destination, 0, &best, &source) != NO_ERROR ||
      best.InterfaceLuid.Value != physical_luid) return TunNetworkError::unavailable;
  InitializeIpForwardEntry(&best);
  MIB_IPFORWARD_ROW2 uplink{};
  if (GetBestRoute2(&physical, 0, nullptr, &destination, 0, &uplink, &source) != NO_ERROR) return TunNetworkError::unavailable;
  best.InterfaceLuid = physical;
  best.DestinationPrefix.Prefix = destination;
  best.DestinationPrefix.PrefixLength = destination.si_family == AF_INET ? 32 : 128;
  best.NextHop = uplink.NextHop;
  best.Metric = 1;
  best.Protocol = MIB_IPPROTO_NETMGMT;
  candidate.routes.push_back(best);
  for (const int family : {AF_INET, AF_INET6}) {
    MIB_IPFORWARD_ROW2 route{};
    InitializeIpForwardEntry(&route);
    route.InterfaceLuid = luid;
    route.DestinationPrefix.Prefix.si_family = static_cast<ADDRESS_FAMILY>(family);
    route.DestinationPrefix.PrefixLength = 0;
    route.NextHop.si_family = static_cast<ADDRESS_FAMILY>(family);
    route.Metric = 1;
    route.Protocol = MIB_IPPROTO_NETMGMT;
    candidate.routes.push_back(route);
    MIB_UNICASTIPADDRESS_ROW address{};
    InitializeUnicastIpAddressEntry(&address);
    address.InterfaceLuid = luid;
    if (!Parse(family == AF_INET ? "198.18.0.1" : "fd42:6672:6565::1", &address.Address)) return TunNetworkError::invalid_policy;
    address.OnLinkPrefixLength = family == AF_INET ? 30 : 64;
    address.PrefixOrigin = IpPrefixOriginManual;
    address.SuffixOrigin = IpSuffixOriginManual;
    address.SkipAsSource = FALSE;
    candidate.addresses.push_back(address);
  }
  for (const auto& intended : candidate.routes) {
    auto current = intended;
    const DWORD status = ReadRoute(&current);
    if (status == NO_ERROR) return TunNetworkError::conflict;
    if (status != ERROR_NOT_FOUND) return TunNetworkError::unavailable;
  }
  for (const auto& intended : candidate.addresses) {
    auto current = intended;
    const DWORD status = ReadAddress(&current);
    if (status == NO_ERROR) return TunNetworkError::conflict;
    if (status != ERROR_NOT_FOUND) return TunNetworkError::unavailable;
  }
  const auto dns = Dns(owned_adapter, &candidate.original_dns);
  if (dns != TunNetworkError::none) return dns;
  if (DnsV6(luid, &candidate.original_dns_v6) != TunNetworkError::none ||
      !candidate.original_dns.empty() || !candidate.original_dns_v6.empty()) return TunNetworkError::conflict;
  *plan = std::move(candidate);
  return TunNetworkError::none;
}

TunNetworkError ApplyTunNetwork(const TunNetworkPlan& plan,
                               const std::function<bool()>& before_write) {
  if (!Identity(plan)) return TunNetworkError::conflict;
  if (!before_write()) return TunNetworkError::aborted;
  for (const auto& row : plan.addresses) {
    const DWORD status = CreateUnicastIpAddressEntry(&row);
    if (status != NO_ERROR) return status == ERROR_ACCESS_DENIED ? TunNetworkError::permission : TunNetworkError::conflict;
  }
  for (const auto& row : plan.routes) {
    const DWORD status = CreateIpForwardEntry2(&row);
    if (status != NO_ERROR) return status == ERROR_ACCESS_DENIED ? TunNetworkError::permission : TunNetworkError::conflict;
  }
  std::wstring current;
  if (Dns(plan.adapter_guid, &current) != TunNetworkError::none || current != plan.original_dns) return TunNetworkError::conflict;
  const auto status = SetDns(plan.adapter_guid, plan.owned_dns);
  if (status != TunNetworkError::none) return status;
  if (DnsV6(plan.adapter_luid, &current) != TunNetworkError::none || current != plan.original_dns_v6) return TunNetworkError::conflict;
  const auto ipv6 = SetDns(plan.adapter_guid, plan.owned_dns_v6, true);
  if (ipv6 != TunNetworkError::none) return ipv6;
  return VerifyTunNetwork(plan);
}

TunNetworkError VerifyTunNetwork(const TunNetworkPlan& plan) {
  if (!Identity(plan)) return TunNetworkError::conflict;
  for (const auto& intended : plan.routes) {
    auto current = intended;
    if (ReadRoute(&current) != NO_ERROR || !SameRoute(current, intended)) return TunNetworkError::verification;
  }
  for (const auto& intended : plan.addresses) {
    auto current = intended;
    if (ReadAddress(&current) != NO_ERROR || !SameUnicast(current, intended)) return TunNetworkError::verification;
  }
  std::wstring current;
  if (Dns(plan.adapter_guid, &current) != TunNetworkError::none || current != plan.owned_dns) return TunNetworkError::verification;
  return DnsV6(plan.adapter_luid, &current) == TunNetworkError::none && current == plan.owned_dns_v6
      ? TunNetworkError::none : TunNetworkError::verification;
}

TunNetworkError RestoreTunNetwork(const TunNetworkPlan& plan) {
  const bool present = Identity(plan);
  if (!present && !AbsentIdentity(plan)) return TunNetworkError::conflict;
  std::wstring current = plan.original_dns;
  if (present && (Dns(plan.adapter_guid, &current) != TunNetworkError::none ||
      (current != plan.owned_dns && current != plan.original_dns))) return TunNetworkError::conflict;
  std::wstring current_v6 = plan.original_dns_v6;
  if (present && (DnsV6(plan.adapter_luid, &current_v6) != TunNetworkError::none ||
      (current_v6 != plan.owned_dns_v6 && current_v6 != plan.original_dns_v6))) return TunNetworkError::conflict;
  for (const auto& intended : plan.routes) {
    auto row = intended;
    const DWORD status = ReadRoute(&row);
    if (status == ERROR_NOT_FOUND) continue;
    if (status != NO_ERROR || !SameRoute(row, intended)) return TunNetworkError::conflict;
  }
  for (const auto& intended : plan.addresses) {
    auto row = intended;
    const DWORD status = ReadAddress(&row);
    if (status == ERROR_NOT_FOUND) continue;
    if (status != NO_ERROR || !SameUnicast(row, intended)) return TunNetworkError::conflict;
  }
  if (current == plan.owned_dns && SetDns(plan.adapter_guid, plan.original_dns) != TunNetworkError::none) return TunNetworkError::unavailable;
  if (current_v6 == plan.owned_dns_v6 && SetDns(plan.adapter_guid, plan.original_dns_v6, true) != TunNetworkError::none) return TunNetworkError::unavailable;
  for (auto iterator = plan.routes.rbegin(); iterator != plan.routes.rend(); ++iterator) {
    const DWORD status = DeleteIpForwardEntry2(&*iterator);
    if (status != NO_ERROR && status != ERROR_NOT_FOUND) return TunNetworkError::unavailable;
  }
  for (auto iterator = plan.addresses.rbegin(); iterator != plan.addresses.rend(); ++iterator) {
    const DWORD status = DeleteUnicastIpAddressEntry(&*iterator);
    if (status != NO_ERROR && status != ERROR_NOT_FOUND) return TunNetworkError::unavailable;
  }
  if (present && (Dns(plan.adapter_guid, &current) != TunNetworkError::none || current != plan.original_dns)) return TunNetworkError::verification;
  if (present && (DnsV6(plan.adapter_luid, &current_v6) != TunNetworkError::none || current_v6 != plan.original_dns_v6)) return TunNetworkError::verification;
  for (const auto& intended : plan.routes) { auto row = intended; if (ReadRoute(&row) != ERROR_NOT_FOUND) return TunNetworkError::verification; }
  for (const auto& intended : plan.addresses) { auto row = intended; if (ReadAddress(&row) != ERROR_NOT_FOUND) return TunNetworkError::verification; }
  return TunNetworkError::none;
}

}
