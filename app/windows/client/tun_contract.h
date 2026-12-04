#ifndef FREELY_TUN_CONTRACT_H
#define FREELY_TUN_CONTRACT_H

#include <cstdint>
#include <string>

#include "client_contract.h"

namespace freely::client {

enum class TunOperation { connect, disconnect, status, recover };

struct TunCommand {
  TunOperation operation = TunOperation::status;
  uint64_t generation = 0;
  uint64_t deadline_tick_ms = 0;
  ConnectRequest request;
};

uint64_t TunAdapterRecoveryLuid(uint64_t recorded, uint64_t by_guid, uint64_t by_name);
bool TunDeadlineValid(uint64_t deadline, uint64_t now);
bool ParseTunCommand(const std::string& input, TunCommand* command);
std::string EncodeTunJson(const JsonValue& value);
std::string EncodeTunReply(const SafeNativeReply& reply);

}

#endif
