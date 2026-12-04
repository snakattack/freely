#include "../../windows/client/tun_contract.h"

#include <cassert>
#include <iostream>
#include <string>

namespace {

std::string Configuration(bool tun) {
  const std::string extra = tun
      ? R"(,{"tag":"freely-tun","protocol":"tun","port":0,"settings":{"name":"freely-0123456789abcdef0123456789abcdef","MTU":1500,"userLevel":0}})"
      : "";
  const std::string tag = tun ? R"(,"freely-tun")" : "";
  return R"({"log":{"access":"none","error":"none","loglevel":"none"},"inbounds":[{"tag":"freely-http","protocol":"http","listen":"127.0.0.1","port":10808,"settings":{}})" +
         extra +
         R"(],"outbounds":[{"tag":"freely-proxy","protocol":"vless","settings":{"vnext":[{"address":"example.test","port":443,"users":[{"id":"00000000-0000-4000-8000-000000000001","encryption":"none","flow":"xtls-rprx-vision"}]}]},"streamSettings":{"network":"tcp","security":"reality","realitySettings":{"serverName":"example.test","fingerprint":"chrome","password":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","shortId":"0123456789abcdef"}}},{"tag":"freely-block","protocol":"blackhole","settings":{}}],"routing":{"domainStrategy":"AsIs","rules":[{"type":"field","inboundTag":["freely-http")" +
         tag + R"(],"outboundTag":"freely-proxy"}]}})";
}

}

int main() {
  using namespace freely::client;
  assert(TunAdapterRecoveryLuid(0, 42, 42) == 42);
  assert(TunAdapterRecoveryLuid(42, 42, 42) == 42);
  assert(TunAdapterRecoveryLuid(0, 42, 43) == 0);
  assert(TunAdapterRecoveryLuid(41, 42, 42) == 0);
  assert(TunAdapterRecoveryLuid(0, 0, 42) == 0);
  assert(TunAdapterRecoveryLuid(0, 42, 0) == 0);
  assert(TunAdapterRecoveryLuid(0, 0, 0) == 0);
  TunCommand command;
  assert(TunDeadlineValid(26000, 1000));
  assert(!TunDeadlineValid(26001, 1000));
  assert(!TunDeadlineValid(1000, 1000));
  assert(!TunDeadlineValid(999, 1000));
  assert(!TunDeadlineValid(UINT64_MAX, 1000));
  assert(ParseTunCommand("{\"version\":1,\"operation\":\"status\",\"generation\":1}", &command));
  assert(command.operation == TunOperation::status && command.generation == 1);
  assert(ParseTunCommand("{\"version\":1,\"operation\":\"disconnect\",\"generation\":9223372036854775807}", &command));
  assert(!ParseTunCommand("{\"version\":1,\"operation\":\"status\",\"generation\":0}", &command));
  assert(!ParseTunCommand("{\"version\":1,\"operation\":\"status\",\"generation\":1,\"path\":\"xray.exe\"}", &command));
  assert(!ParseTunCommand("{\"version\":1,\"operation\":\"status\",\"generation\":1,\"generation\":2}", &command));
  assert(!ParseTunCommand("{\"version\":1,\"operation\":\"shell\",\"generation\":1}", &command));
  assert(!ParseTunCommand(std::string(65537, ' '), &command));
  assert(!ParseTunCommand("{\"version\":1,\"operation\":\"connect\",\"generation\":1,\"request\":{\"sessionId\":\"11111111111111111111111111111111\",\"mode\":\"tun\",\"configuration\":\"{}\",\"proxyPort\":18080}}", &command));
  JsonValue connect;
  connect.kind = JsonKind::object;
  JsonValue version;
  version.kind = JsonKind::integer; version.integer = 1;
  connect.object.emplace("version", version);
  connect.object.emplace("generation", version);
  JsonValue operation;
  operation.kind = JsonKind::string; operation.string = "connect";
  connect.object.emplace("operation", operation);
  JsonValue deadline;
  deadline.kind = JsonKind::integer; deadline.integer = 26000;
  connect.object.emplace("deadlineTickMs", deadline);
  JsonValue request;
  request.kind = JsonKind::object;
  JsonValue text;
  text.kind = JsonKind::string; text.string = "0123456789abcdef0123456789abcdef";
  request.object.emplace("sessionId", text);
  text.string = "tun"; request.object.emplace("mode", text);
  text.string = Configuration(true); request.object.emplace("configuration", text);
  JsonValue port;
  port.kind = JsonKind::integer; port.integer = 10808;
  request.object.emplace("proxyPort", port);
  connect.object.emplace("request", request);
  assert(ParseTunCommand(EncodeTunJson(connect), &command));
  assert(command.deadline_tick_ms == 26000 && command.operation == TunOperation::connect);
  connect.object.erase("deadlineTickMs");
  assert(!ParseTunCommand(EncodeTunJson(connect), &command));
  deadline.integer = 0; connect.object.emplace("deadlineTickMs", deadline);
  assert(!ParseTunCommand(EncodeTunJson(connect), &command));
  connect.object.at("deadlineTickMs").integer = -1;
  assert(!ParseTunCommand(EncodeTunJson(connect), &command));
  connect.object.at("deadlineTickMs").integer = 26000;
  connect.object.at("request").object.emplace("executable", text);
  assert(!ParseTunCommand(EncodeTunJson(connect), &command));
  assert(!ParseTunCommand("{\"version\":1,\"operation\":\"status\",\"generation\":1,\"deadlineTickMs\":26000}", &command));
  SafeNativeReply reply;
  reply.error = "permissionDenied";
  JsonValue value;
  assert(ParseJson(EncodeTunReply(reply), &value));
  assert(value.object.size() == 9);
  assert(value.Get("cleanupVerified")->boolean);
  assert(!value.Get("trafficVerified")->boolean);
  assert(value.Get("error")->string == "permissionDenied");
  for (const auto& pair : {std::pair<std::string, std::string>{"clientSessionActive", "busy"},
                           {"ownershipConflict", "conflict"},
                           {"protectionFailure", "leakProtection"},
                           {"tunSetup", "tunInitialization"},
                           {"connectivityUnverified", "connectivity"}}) {
    for (const bool clean : {false, true}) {
      reply.state = "failed";
      reply.error = pair.first;
      reply.cleanup_verified = clean;
      reply.recovery_required = !clean;
      assert(ParseJson(EncodeTunReply(reply), &value));
      assert(value.Get("state")->string == "failed");
      assert(value.Get("error")->string == pair.second);
      assert(value.Get("cleanupVerified")->boolean == clean);
      assert(value.Get("recoveryRequired")->boolean == !clean);
      assert(!value.Get("runtimeAlive")->boolean);
      assert(!value.Get("trafficVerified")->boolean);
    }
  }
  std::cout << "TUN contract, adapter recovery and error roundtrip tests passed\n";
  return 0;
}
