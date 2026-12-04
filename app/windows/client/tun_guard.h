#ifndef FREELY_TUN_GUARD_H
#define FREELY_TUN_GUARD_H

#include <winsock2.h>
#include <windows.h>
#include <fwpmu.h>

#include <cstdint>
#include <string>
#include <vector>

namespace freely::client {

enum class TunGuardError { none, invalid_policy, permission, conflict, unavailable, verification };

struct TunGuardPolicy {
  std::string session_id;
  std::wstring protected_image;
  std::string endpoint;
  uint16_t endpoint_port = 0;
  uint64_t physical_luid = 0;
  uint64_t tun_luid = 0;
};

struct TunGuardPlan {
  TunGuardPolicy policy;
  GUID provider{};
  GUID sublayer{};
  std::vector<GUID> filters;
};

TunGuardError PrepareTunGuard(const TunGuardPolicy& policy, TunGuardPlan* plan);
TunGuardError InstallTunGuard(const TunGuardPlan& plan);
TunGuardError ReplaceTunGuardInterface(const TunGuardPlan& original, const TunGuardPlan& expected);
TunGuardError VerifyTunGuard(const TunGuardPlan& plan);
bool TunGuardAbsent(const TunGuardPlan& plan);
TunGuardError RemoveTunGuard(const TunGuardPlan& plan);

}

#endif
