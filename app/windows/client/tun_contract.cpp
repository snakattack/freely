#include "tun_contract.h"

#include <set>
#include <limits>

namespace freely::client {
namespace {

bool Keys(const JsonValue& value, const std::set<std::string>& keys) {
  if (value.kind != JsonKind::object || value.object.size() != keys.size()) return false;
  for (const auto& item : value.object) if (keys.count(item.first) == 0) return false;
  return true;
}

const std::string* Text(const JsonValue& value, const std::string& key) {
  const auto* field = value.Get(key);
  return field != nullptr && field->kind == JsonKind::string ? &field->string : nullptr;
}

std::string Quoted(const std::string& value) {
  const char* digits = "0123456789abcdef";
  std::string output = "\"";
  for (const auto character : value) {
    const auto byte = static_cast<unsigned char>(character);
    if (character == '"' || character == '\\') { output.push_back('\\'); output.push_back(character); }
    else if (byte < 32) { output += "\\u00"; output.push_back(digits[byte >> 4]); output.push_back(digits[byte & 15]); }
    else output.push_back(character);
  }
  output.push_back('"');
  return output;
}

}

uint64_t TunAdapterRecoveryLuid(uint64_t recorded, uint64_t by_guid, uint64_t by_name) {
  if (by_guid == 0 || by_guid != by_name || (recorded != 0 && recorded != by_guid)) return 0;
  return by_guid;
}

bool TunDeadlineValid(uint64_t deadline, uint64_t now) {
  return deadline <= static_cast<uint64_t>(std::numeric_limits<int64_t>::max()) &&
      deadline > now && deadline - now <= 25000;
}

bool ParseTunCommand(const std::string& input, TunCommand* command) {
  if (command == nullptr || input.empty() || input.size() > 65536) return false;
  JsonValue value;
  if (!ParseJson(input, &value)) return false;
  const auto* version = value.Get("version");
  const auto* generation = value.Get("generation");
  const auto* operation = Text(value, "operation");
  if (version == nullptr || version->kind != JsonKind::integer || version->integer != 1 ||
      generation == nullptr || generation->kind != JsonKind::integer || generation->integer <= 0 || operation == nullptr) return false;
  TunCommand candidate;
  candidate.generation = static_cast<uint64_t>(generation->integer);
  if (*operation == "connect") {
    if (!Keys(value, {"version", "operation", "generation", "deadlineTickMs", "request"})) return false;
    const auto* deadline = value.Get("deadlineTickMs");
    if (deadline == nullptr || deadline->kind != JsonKind::integer || deadline->integer <= 0) return false;
    candidate.deadline_tick_ms = static_cast<uint64_t>(deadline->integer);
    const auto* request = value.Get("request");
    if (request == nullptr || !Keys(*request, {"sessionId", "mode", "configuration", "proxyPort"})) return false;
    const auto* session = Text(*request, "sessionId");
    const auto* mode = Text(*request, "mode");
    const auto* configuration = Text(*request, "configuration");
    const auto* port = request->Get("proxyPort");
    if (session == nullptr || mode == nullptr || *mode != "tun" || configuration == nullptr || port == nullptr ||
        port->kind != JsonKind::integer || port->integer < 1 || port->integer > 65535) return false;
    candidate.operation = TunOperation::connect;
    candidate.request = {*session, *mode, *configuration, static_cast<int32_t>(port->integer)};
    if (!ValidateConnectRequest(candidate.request)) return false;
  } else {
    if (!Keys(value, {"version", "operation", "generation"})) return false;
    if (*operation == "disconnect") candidate.operation = TunOperation::disconnect;
    else if (*operation == "status") candidate.operation = TunOperation::status;
    else if (*operation == "recover") candidate.operation = TunOperation::recover;
    else return false;
  }
  *command = std::move(candidate);
  return true;
}

std::string EncodeTunJson(const JsonValue& value) {
  if (value.kind == JsonKind::null_value) return "null";
  if (value.kind == JsonKind::boolean) return value.boolean ? "true" : "false";
  if (value.kind == JsonKind::integer) return std::to_string(value.integer);
  if (value.kind == JsonKind::string) return Quoted(value.string);
  const bool array = value.kind == JsonKind::array;
  std::string output = array ? "[" : "{";
  bool first = true;
  if (array) {
    for (const auto& item : value.array) {
      if (!first) output += ",";
      first = false;
      output += EncodeTunJson(item);
    }
  } else {
    for (const auto& item : value.object) {
      if (!first) output += ",";
      first = false;
      output += Quoted(item.first) + ":" + EncodeTunJson(item.second);
    }
  }
  output += array ? "]" : "}";
  return output;
}

std::string EncodeTunReply(const SafeNativeReply& reply) {
  const auto boolean = [](bool value) { return value ? "true" : "false"; };
  std::string error = reply.error;
  if (error == "clientSessionActive") error = "busy";
  else if (error == "ownershipConflict") error = "conflict";
  else if (error == "protectionFailure") error = "leakProtection";
  else if (error == "tunSetup") error = "tunInitialization";
  else if (error == "connectivityUnverified") error = "connectivity";
  return "{\"state\":" + Quoted(reply.state) + ",\"sessionId\":" + Quoted(reply.session_id) +
      ",\"mode\":" + Quoted(reply.mode) + ",\"error\":" + Quoted(error) +
      ",\"runtimeAlive\":" + boolean(reply.runtime_alive) + ",\"integrationReady\":" + boolean(reply.integration_ready) +
      ",\"trafficVerified\":" + boolean(reply.traffic_verified) + ",\"cleanupVerified\":" + boolean(reply.cleanup_verified) +
      ",\"recoveryRequired\":" + boolean(reply.recovery_required) + "}";
}

}
