#include "tun_guard.h"

#include <aclapi.h>
#include <objbase.h>
#include <sddl.h>
#include <ws2tcpip.h>

#include <algorithm>
#include <array>
#include <cwctype>
#include <cstring>
#include <limits>
#include <memory>

#include "client_contract.h"
#include "tun_journal.h"

namespace freely::client {
namespace {

constexpr uint64_t kBlockWeight = 1;
constexpr uint64_t kPermitWeight = 10;

struct Engine {
  HANDLE handle = nullptr;
  ~Engine() { if (handle != nullptr) FwpmEngineClose0(handle); }
};

struct Security {
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  ~Security() { if (descriptor != nullptr) LocalFree(descriptor); }
};

struct Rule {
  GUID layer{};
  bool boot = false;
  bool permit = false;
  bool loopback = false;
  bool endpoint = false;
  bool application = false;
  bool tunnel = false;
};

bool Equal(const GUID& left, const GUID& right) {
  return InlineIsEqualGUID(left, right) != 0;
}


bool Policy(const TunGuardPolicy& policy, int* family, std::array<uint8_t, 16>* address) {
  if (!IsSessionId(policy.session_id) || policy.endpoint_port == 0 ||
      policy.physical_luid == 0 || policy.physical_luid == policy.tun_luid ||
      !IsProtectedTunPath(policy.protected_image, true)) return false;
  IN_ADDR ipv4{};
  IN6_ADDR ipv6{};
  if (InetPtonA(AF_INET, policy.endpoint.c_str(), &ipv4) == 1) {
    *family = AF_INET;
    std::copy_n(reinterpret_cast<const uint8_t*>(&ipv4), 4, address->begin());
    return true;
  }
  if (InetPtonA(AF_INET6, policy.endpoint.c_str(), &ipv6) == 1) {
    *family = AF_INET6;
    std::copy_n(reinterpret_cast<const uint8_t*>(&ipv6), 16, address->begin());
    return true;
  }
  return false;
}

std::vector<Rule> Rules(int endpoint_family) {
  const GUID connect[] = {FWPM_LAYER_ALE_AUTH_CONNECT_V4, FWPM_LAYER_ALE_AUTH_CONNECT_V6};
  const GUID accept[] = {FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V4, FWPM_LAYER_ALE_AUTH_RECV_ACCEPT_V6};
  const GUID transport[] = {FWPM_LAYER_OUTBOUND_TRANSPORT_V4, FWPM_LAYER_OUTBOUND_TRANSPORT_V6};
  const GUID packets[] = {FWPM_LAYER_OUTBOUND_IPPACKET_V4, FWPM_LAYER_OUTBOUND_IPPACKET_V6};
  const GUID forward[] = {FWPM_LAYER_IPFORWARD_V4, FWPM_LAYER_IPFORWARD_V6};
  std::vector<Rule> rules;
  for (int family = 0; family < 2; ++family) {
    for (const auto& layer : {connect[family], accept[family], transport[family]}) {
      const bool ale = !Equal(layer, transport[family]);
      rules.push_back({layer});
      rules.push_back({layer, false, true, true});
      rules.push_back({layer, false, true, false, false, false, true});
      if (family == (endpoint_family == AF_INET ? 0 : 1)) {
        rules.push_back({layer, false, true, false, true, ale});
      }
    }
    rules.push_back({forward[family]});
    rules.push_back({packets[family], true});
    rules.push_back({packets[family], true, true, true});
  }
  return rules;
}

TunGuardError Open(Engine* engine) {
  FWPM_SESSION0 session{};
  session.txnWaitTimeoutInMSec = 3000;
  const DWORD status = FwpmEngineOpen0(nullptr, RPC_C_AUTHN_WINNT, nullptr, &session, &engine->handle);
  if (status == ERROR_ACCESS_DENIED) return TunGuardError::permission;
  return status == ERROR_SUCCESS ? TunGuardError::none : TunGuardError::unavailable;
}

using SecurityQuery = DWORD (WINAPI*)(HANDLE, const GUID*, SECURITY_INFORMATION, PSID*, PSID*, PACL*, PACL*, PSECURITY_DESCRIPTOR*);

bool ProtectedObject(HANDLE engine, const GUID& key, SecurityQuery query) {
  PSID owner = nullptr; PACL acl = nullptr; PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (query(engine, &key, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION, &owner, nullptr,
      &acl, nullptr, &descriptor) != ERROR_SUCCESS) return false;
  bool valid = owner != nullptr && (IsWellKnownSid(owner, WinLocalSystemSid) ||
      IsWellKnownSid(owner, WinBuiltinAdministratorsSid)) && acl != nullptr && acl->AceCount == 2;
  for (DWORD index = 0; valid && index < acl->AceCount; ++index) {
    void* raw = nullptr;
    if (!GetAce(acl, index, &raw)) { valid = false; break; }
    const auto* header = static_cast<ACE_HEADER*>(raw);
    if (header->AceType != ACCESS_ALLOWED_ACE_TYPE || header->AceFlags != 0) { valid = false; break; }
    const auto* ace = static_cast<ACCESS_ALLOWED_ACE*>(raw);
    auto* sid = const_cast<DWORD*>(&ace->SidStart);
    if (!IsWellKnownSid(sid, WinLocalSystemSid) && !IsWellKnownSid(sid, WinBuiltinAdministratorsSid)) valid = false;
  }
  FwpmFreeMemory0(reinterpret_cast<void**>(&descriptor));
  return valid;
}

bool HighestPriority(HANDLE engine, const GUID& owned) {
  HANDLE enumeration = nullptr;
  if (FwpmSubLayerCreateEnumHandle0(engine, nullptr, &enumeration) != ERROR_SUCCESS) return false;
  bool valid = true;
  size_t count = 0;
  for (;;) {
    FWPM_SUBLAYER0** items = nullptr; UINT32 returned = 0;
    if (FwpmSubLayerEnum0(engine, enumeration, 256, &items, &returned) != ERROR_SUCCESS) { valid = false; break; }
    for (UINT32 index = 0; valid && index < returned; ++index)
      if (!Equal(items[index]->subLayerKey, owned) && items[index]->weight == std::numeric_limits<uint16_t>::max()) valid = false;
    if (items != nullptr) FwpmFreeMemory0(reinterpret_cast<void**>(&items));
    count += returned;
    if (!valid || returned == 0) break;
    if (count > 4096) { valid = false; break; }
  }
  FwpmSubLayerDestroyEnumHandle0(engine, enumeration);
  return valid;
}

void Condition(std::vector<FWPM_FILTER_CONDITION0>* conditions, const GUID& key,
               FWP_DATA_TYPE type, uint64_t value) {
  FWPM_FILTER_CONDITION0 condition{};
  condition.fieldKey = key;
  condition.matchType = FWP_MATCH_EQUAL;
  condition.conditionValue.type = type;
  if (type == FWP_UINT8) condition.conditionValue.uint8 = static_cast<uint8_t>(value);
  if (type == FWP_UINT16) condition.conditionValue.uint16 = static_cast<uint16_t>(value);
  if (type == FWP_UINT32) condition.conditionValue.uint32 = static_cast<uint32_t>(value);
  conditions->push_back(condition);
}

bool SameConditions(const FWPM_FILTER0& filter, const Rule& rule, const TunGuardPlan& plan,
                    int family, const std::array<uint8_t, 16>& address, const FWP_BYTE_BLOB& app) {
  const uint32_t expected = static_cast<uint32_t>((rule.endpoint ? 4 : 0) +
      (rule.tunnel ? 1 : 0) + (rule.application ? 1 : 0) + (rule.loopback ? 1 : 0));
  if (filter.numFilterConditions != expected || (expected != 0 && filter.filterCondition == nullptr)) return false;
  std::vector<GUID> seen;
  for (uint32_t index = 0; index < expected; ++index) {
    const auto& condition = filter.filterCondition[index];
    for (const auto& key : seen) if (Equal(key, condition.fieldKey)) return false;
    seen.push_back(condition.fieldKey);
    const auto& value = condition.conditionValue;
    if (Equal(condition.fieldKey, FWPM_CONDITION_FLAGS)) {
      if (!rule.loopback || condition.matchType != FWP_MATCH_FLAGS_ALL_SET || value.type != FWP_UINT32 ||
          value.uint32 != FWP_CONDITION_FLAG_IS_LOOPBACK) return false;
      continue;
    }
    if (condition.matchType != FWP_MATCH_EQUAL) return false;
    if (Equal(condition.fieldKey, FWPM_CONDITION_IP_LOCAL_INTERFACE)) {
      if ((!rule.endpoint && !rule.tunnel) || value.type != FWP_UINT64 || value.uint64 == nullptr ||
          *value.uint64 != (rule.tunnel ? plan.policy.tun_luid : plan.policy.physical_luid)) return false;
    } else if (Equal(condition.fieldKey, FWPM_CONDITION_IP_REMOTE_PORT)) {
      if (!rule.endpoint || value.type != FWP_UINT16 || value.uint16 != plan.policy.endpoint_port) return false;
    } else if (Equal(condition.fieldKey, FWPM_CONDITION_IP_PROTOCOL)) {
      if (!rule.endpoint || value.type != FWP_UINT8 || value.uint8 != IPPROTO_TCP) return false;
    } else if (Equal(condition.fieldKey, FWPM_CONDITION_ALE_APP_ID)) {
      if (!rule.application || value.type != FWP_BYTE_BLOB_TYPE || value.byteBlob == nullptr ||
          value.byteBlob->size != app.size || value.byteBlob->data == nullptr ||
          std::memcmp(value.byteBlob->data, app.data, app.size) != 0) return false;
    } else if (Equal(condition.fieldKey, FWPM_CONDITION_IP_REMOTE_ADDRESS)) {
      if (!rule.endpoint) return false;
      if (family == AF_INET) {
        IN_ADDR raw{};
        std::copy_n(address.begin(), 4, reinterpret_cast<uint8_t*>(&raw));
        if (value.type != FWP_V4_ADDR_MASK || value.v4AddrMask == nullptr ||
            value.v4AddrMask->addr != ntohl(raw.S_un.S_addr) || value.v4AddrMask->mask != 0xffffffff) return false;
      } else if (value.type != FWP_V6_ADDR_MASK || value.v6AddrMask == nullptr ||
          value.v6AddrMask->prefixLength != 128 || std::memcmp(value.v6AddrMask->addr, address.data(), 16) != 0) return false;
    } else return false;
  }
  return true;
}

TunGuardError AddFilter(HANDLE engine, const TunGuardPlan& plan, const Rule& rule,
                       const GUID& key, int family, const std::array<uint8_t, 16>& address,
                       FWP_BYTE_BLOB* app, PSECURITY_DESCRIPTOR descriptor) {
  std::vector<FWPM_FILTER_CONDITION0> conditions;
  uint64_t interface_id = rule.tunnel ? plan.policy.tun_luid : plan.policy.physical_luid;
  if (rule.tunnel || rule.endpoint) {
    FWPM_FILTER_CONDITION0 condition{};
    condition.fieldKey = FWPM_CONDITION_IP_LOCAL_INTERFACE;
    condition.matchType = FWP_MATCH_EQUAL;
    condition.conditionValue.type = FWP_UINT64;
    condition.conditionValue.uint64 = &interface_id;
    conditions.push_back(condition);
  }
  FWP_V4_ADDR_AND_MASK v4{};
  FWP_V6_ADDR_AND_MASK v6{};
  if (rule.endpoint) {
    FWPM_FILTER_CONDITION0 condition{};
    condition.fieldKey = FWPM_CONDITION_IP_REMOTE_ADDRESS;
    condition.matchType = FWP_MATCH_EQUAL;
    if (family == AF_INET) {
      IN_ADDR raw{};
      std::copy_n(address.begin(), 4, reinterpret_cast<uint8_t*>(&raw));
      v4.addr = ntohl(raw.S_un.S_addr);
      v4.mask = 0xffffffff;
      condition.conditionValue.type = FWP_V4_ADDR_MASK;
      condition.conditionValue.v4AddrMask = &v4;
    } else {
      std::copy_n(address.begin(), 16, v6.addr);
      v6.prefixLength = 128;
      condition.conditionValue.type = FWP_V6_ADDR_MASK;
      condition.conditionValue.v6AddrMask = &v6;
    }
    conditions.push_back(condition);
    Condition(&conditions, FWPM_CONDITION_IP_REMOTE_PORT, FWP_UINT16, plan.policy.endpoint_port);
    Condition(&conditions, FWPM_CONDITION_IP_PROTOCOL, FWP_UINT8, IPPROTO_TCP);
  }
  if (rule.application) {
    FWPM_FILTER_CONDITION0 condition{};
    condition.fieldKey = FWPM_CONDITION_ALE_APP_ID;
    condition.matchType = FWP_MATCH_EQUAL;
    condition.conditionValue.type = FWP_BYTE_BLOB_TYPE;
    condition.conditionValue.byteBlob = app;
    conditions.push_back(condition);
  }
  if (rule.loopback) {
    Condition(&conditions, FWPM_CONDITION_FLAGS, FWP_UINT32, FWP_CONDITION_FLAG_IS_LOOPBACK);
    conditions.back().matchType = FWP_MATCH_FLAGS_ALL_SET;
  }
  FWPM_FILTER0 filter{};
  filter.filterKey = key;
  filter.displayData.name = const_cast<wchar_t*>(L"Freely owned TUN guard");
  filter.providerKey = const_cast<GUID*>(&plan.provider);
  filter.subLayerKey = plan.sublayer;
  filter.layerKey = rule.layer;
  filter.flags = rule.boot ? FWPM_FILTER_FLAG_BOOTTIME : FWPM_FILTER_FLAG_PERSISTENT;
  filter.action.type = rule.permit ? FWP_ACTION_PERMIT : FWP_ACTION_BLOCK;
  uint64_t weight = rule.permit ? kPermitWeight : kBlockWeight;
  filter.weight.type = FWP_UINT64;
  filter.weight.uint64 = &weight;
  filter.numFilterConditions = static_cast<uint32_t>(conditions.size());
  filter.filterCondition = conditions.data();
  return FwpmFilterAdd0(engine, &filter, descriptor, nullptr) == ERROR_SUCCESS
      ? TunGuardError::none : TunGuardError::unavailable;
}

TunGuardError VerifyOn(HANDLE engine, const TunGuardPlan& plan) {
  int family = 0;
  std::array<uint8_t, 16> address{};
  if (!Policy(plan.policy, &family, &address)) return TunGuardError::invalid_policy;
  const auto rules = Rules(family);
  if (rules.size() != plan.filters.size()) return TunGuardError::invalid_policy;

  FWPM_PROVIDER0* provider = nullptr;
  FWPM_SUBLAYER0* sublayer = nullptr;
  bool objects = FwpmProviderGetByKey0(engine, &plan.provider, &provider) == ERROR_SUCCESS &&
      FwpmSubLayerGetByKey0(engine, &plan.sublayer, &sublayer) == ERROR_SUCCESS;
  objects = objects && provider != nullptr && provider->flags == FWPM_PROVIDER_FLAG_PERSISTENT &&
      sublayer != nullptr && sublayer->flags == FWPM_SUBLAYER_FLAG_PERSISTENT && sublayer->providerKey != nullptr &&
      Equal(*sublayer->providerKey, plan.provider) && sublayer->weight == std::numeric_limits<uint16_t>::max() &&
      ProtectedObject(engine, plan.provider, FwpmProviderGetSecurityInfoByKey0) &&
      ProtectedObject(engine, plan.sublayer, FwpmSubLayerGetSecurityInfoByKey0) && HighestPriority(engine, plan.sublayer);
  if (provider != nullptr) FwpmFreeMemory0(reinterpret_cast<void**>(&provider));
  if (sublayer != nullptr) FwpmFreeMemory0(reinterpret_cast<void**>(&sublayer));
  if (!objects) return TunGuardError::verification;
  FWP_BYTE_BLOB* app = nullptr;
  if (FwpmGetAppIdFromFileName0(plan.policy.protected_image.c_str(), &app) != ERROR_SUCCESS) return TunGuardError::verification;
  bool verified = true;
  for (size_t index = 0; index < plan.filters.size(); ++index) {
    FWPM_FILTER0* filter = nullptr;
    if (FwpmFilterGetByKey0(engine, &plan.filters[index], &filter) != ERROR_SUCCESS) { verified = false; break; }
    const auto& rule = rules[index];
    const bool valid = filter->providerKey != nullptr && Equal(*filter->providerKey, plan.provider) &&
        Equal(filter->subLayerKey, plan.sublayer) && Equal(filter->layerKey, rule.layer) &&
        filter->action.type == static_cast<FWP_ACTION_TYPE>(rule.permit ? FWP_ACTION_PERMIT : FWP_ACTION_BLOCK) &&
        filter->flags == static_cast<UINT32>(rule.boot ? FWPM_FILTER_FLAG_BOOTTIME : FWPM_FILTER_FLAG_PERSISTENT) &&
        filter->weight.type == FWP_UINT64 && filter->weight.uint64 != nullptr &&
        *filter->weight.uint64 == (rule.permit ? kPermitWeight : kBlockWeight) &&
        SameConditions(*filter, rule, plan, family, address, *app) &&
        ProtectedObject(engine, plan.filters[index], FwpmFilterGetSecurityInfoByKey0);
    FwpmFreeMemory0(reinterpret_cast<void**>(&filter));
    if (!valid) { verified = false; break; }
  }
  FwpmFreeMemory0(reinterpret_cast<void**>(&app));
  return verified ? TunGuardError::none : TunGuardError::verification;
}

}

TunGuardError PrepareTunGuard(const TunGuardPolicy& policy, TunGuardPlan* plan) {
  int family = 0;
  std::array<uint8_t, 16> address{};
  if (plan == nullptr || !Policy(policy, &family, &address)) return TunGuardError::invalid_policy;
  TunGuardPlan candidate;
  candidate.policy = policy;
  if (CoCreateGuid(&candidate.provider) != S_OK || CoCreateGuid(&candidate.sublayer) != S_OK) return TunGuardError::unavailable;
  for (const auto& rule : Rules(family)) {
    static_cast<void>(rule);
    GUID key{};
    if (CoCreateGuid(&key) != S_OK) return TunGuardError::unavailable;
    candidate.filters.push_back(key);
  }
  *plan = std::move(candidate);
  return TunGuardError::none;
}

TunGuardError InstallTunGuard(const TunGuardPlan& plan) {
  int family = 0;
  std::array<uint8_t, 16> address{};
  if (!Policy(plan.policy, &family, &address)) return TunGuardError::invalid_policy;
  const auto rules = Rules(family);
  if (rules.size() != plan.filters.size()) return TunGuardError::invalid_policy;
  Engine engine;
  auto status = Open(&engine);
  if (status != TunGuardError::none) return status;
  if (!HighestPriority(engine.handle, plan.sublayer)) return TunGuardError::conflict;
  FWP_BYTE_BLOB* app = nullptr;
  if (FwpmGetAppIdFromFileName0(plan.policy.protected_image.c_str(), &app) != ERROR_SUCCESS) return TunGuardError::invalid_policy;
  Security security;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"O:BAG:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)", SDDL_REVISION_1,
      &security.descriptor, nullptr)) { FwpmFreeMemory0(reinterpret_cast<void**>(&app)); return TunGuardError::permission; }
  if (FwpmTransactionBegin0(engine.handle, 0) != ERROR_SUCCESS) { FwpmFreeMemory0(reinterpret_cast<void**>(&app)); return TunGuardError::unavailable; }
  FWPM_PROVIDER0 provider{};
  provider.providerKey = plan.provider;
  provider.flags = FWPM_PROVIDER_FLAG_PERSISTENT;
  provider.displayData.name = const_cast<wchar_t*>(L"Freely owned TUN provider");
  FWPM_SUBLAYER0 sublayer{};
  sublayer.subLayerKey = plan.sublayer;
  sublayer.providerKey = const_cast<GUID*>(&plan.provider);
  sublayer.flags = FWPM_SUBLAYER_FLAG_PERSISTENT;
  sublayer.weight = std::numeric_limits<uint16_t>::max();
  sublayer.displayData.name = const_cast<wchar_t*>(L"Freely owned TUN sublayer");
  bool valid = FwpmProviderAdd0(engine.handle, &provider, security.descriptor) == ERROR_SUCCESS &&
      FwpmSubLayerAdd0(engine.handle, &sublayer, security.descriptor) == ERROR_SUCCESS;
  for (size_t index = 0; valid && index < rules.size(); ++index) {
    valid = AddFilter(engine.handle, plan, rules[index], plan.filters[index], family, address, app, security.descriptor) == TunGuardError::none;
  }
  FwpmFreeMemory0(reinterpret_cast<void**>(&app));
  if (!valid || FwpmTransactionCommit0(engine.handle) != ERROR_SUCCESS) {
    FwpmTransactionAbort0(engine.handle);
    return TunGuardError::unavailable;
  }
  return VerifyTunGuard(plan);
}

TunGuardError ReplaceTunGuardInterface(const TunGuardPlan& original, const TunGuardPlan& expected) {
  if (original.policy.session_id != expected.policy.session_id ||
      original.policy.protected_image != expected.policy.protected_image ||
      original.policy.endpoint != expected.policy.endpoint || original.policy.endpoint_port != expected.policy.endpoint_port ||
      original.policy.physical_luid != expected.policy.physical_luid || original.policy.tun_luid != 0 ||
      expected.policy.tun_luid == 0 || !Equal(original.provider, expected.provider) ||
      !Equal(original.sublayer, expected.sublayer) || original.filters.size() != expected.filters.size()) return TunGuardError::invalid_policy;
  for (size_t index = 0; index < original.filters.size(); ++index)
    if (!Equal(original.filters[index], expected.filters[index])) return TunGuardError::invalid_policy;
  if (VerifyTunGuard(original) != TunGuardError::none) return TunGuardError::conflict;
  int family = 0;
  std::array<uint8_t, 16> address{};
  if (!Policy(expected.policy, &family, &address)) return TunGuardError::invalid_policy;
  Engine engine;
  auto status = Open(&engine);
  if (status != TunGuardError::none) return status;
  FWP_BYTE_BLOB* app = nullptr;
  if (FwpmGetAppIdFromFileName0(expected.policy.protected_image.c_str(), &app) != ERROR_SUCCESS) return TunGuardError::unavailable;
  Security security;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(L"O:BAG:BAD:P(A;;GA;;;SY)(A;;GA;;;BA)", SDDL_REVISION_1,
      &security.descriptor, nullptr) || FwpmTransactionBegin0(engine.handle, 0) != ERROR_SUCCESS) {
    FwpmFreeMemory0(reinterpret_cast<void**>(&app)); return TunGuardError::unavailable;
  }
  const auto rules = Rules(family);
  bool valid = VerifyOn(engine.handle, original) == TunGuardError::none && rules.size() == expected.filters.size();
  for (size_t index = 0; valid && index < rules.size(); ++index) {
    if (!rules[index].tunnel) continue;
    valid = FwpmFilterDeleteByKey0(engine.handle, &expected.filters[index]) == ERROR_SUCCESS &&
        AddFilter(engine.handle, expected, rules[index], expected.filters[index], family, address, app,
                  security.descriptor) == TunGuardError::none;
  }
  FwpmFreeMemory0(reinterpret_cast<void**>(&app));
  if (!valid || FwpmTransactionCommit0(engine.handle) != ERROR_SUCCESS) {
    FwpmTransactionAbort0(engine.handle); return TunGuardError::conflict;
  }
  return VerifyTunGuard(expected);
}

TunGuardError VerifyTunGuard(const TunGuardPlan& plan) {
  Engine engine;
  const auto status = Open(&engine);
  return status == TunGuardError::none ? VerifyOn(engine.handle, plan) : status;
}

bool TunGuardAbsent(const TunGuardPlan& plan) {
  if (plan.filters.empty()) return false;
  Engine engine;
  if (Open(&engine) != TunGuardError::none) return false;
  for (const auto& key : plan.filters) {
    FWPM_FILTER0* filter = nullptr;
    const DWORD status = FwpmFilterGetByKey0(engine.handle, &key, &filter);
    if (filter != nullptr) FwpmFreeMemory0(reinterpret_cast<void**>(&filter));
    if (status != FWP_E_FILTER_NOT_FOUND) return false;
  }
  FWPM_PROVIDER0* provider = nullptr;
  const DWORD provider_status = FwpmProviderGetByKey0(engine.handle, &plan.provider, &provider);
  if (provider != nullptr) FwpmFreeMemory0(reinterpret_cast<void**>(&provider));
  FWPM_SUBLAYER0* sublayer = nullptr;
  const DWORD sublayer_status = FwpmSubLayerGetByKey0(engine.handle, &plan.sublayer, &sublayer);
  if (sublayer != nullptr) FwpmFreeMemory0(reinterpret_cast<void**>(&sublayer));
  return provider_status == FWP_E_PROVIDER_NOT_FOUND && sublayer_status == FWP_E_SUBLAYER_NOT_FOUND;
}

TunGuardError RemoveTunGuard(const TunGuardPlan& plan) {
  if (TunGuardAbsent(plan)) return TunGuardError::none;
  const auto verification = VerifyTunGuard(plan);
  if (verification != TunGuardError::none) return verification;
  Engine engine;
  auto status = Open(&engine);
  if (status != TunGuardError::none) return status;
  if (FwpmTransactionBegin0(engine.handle, 0) != ERROR_SUCCESS) return TunGuardError::unavailable;
  if (VerifyOn(engine.handle, plan) != TunGuardError::none) { FwpmTransactionAbort0(engine.handle); return TunGuardError::conflict; }
  bool valid = true;
  for (const auto& key : plan.filters) {
    if (FwpmFilterDeleteByKey0(engine.handle, &key) != ERROR_SUCCESS) { valid = false; break; }
  }
  if (valid) valid = FwpmSubLayerDeleteByKey0(engine.handle, &plan.sublayer) == ERROR_SUCCESS;
  if (valid) valid = FwpmProviderDeleteByKey0(engine.handle, &plan.provider) == ERROR_SUCCESS;
  if (!valid || FwpmTransactionCommit0(engine.handle) != ERROR_SUCCESS) {
    FwpmTransactionAbort0(engine.handle);
    return TunGuardError::conflict;
  }
  return TunGuardError::none;
}

}
