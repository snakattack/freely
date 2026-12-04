#include "../../windows/client/client_contract.h"

#include <cstdlib>
#include <iostream>
#include <string>

namespace {

int assertions = 0;

void Check(bool condition) {
  ++assertions;
  if (!condition) {
    std::cerr << "Contract assertion " << assertions << " failed\n";
    std::exit(1);
  }
}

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

std::string Replace(std::string input, const std::string& before,
                    const std::string& after) {
  const auto position = input.find(before);
  Check(position != std::string::npos);
  input.replace(position, before.size(), after);
  return input;
}

}

int main() {
  using namespace freely::client;
  JsonValue json;
  Check(ParseJson(R"({"a":[1,true,null,"x"],"b":{}})", &json));
  Check(!ParseJson(R"({"a":1,"a":2})", &json));
  Check(!ParseJson(R"({"a":1,"\u0061":2})", &json));
  Check(!ParseJson(R"({"a":1,})", &json));
  Check(!ParseJson("{\"a\":01}", &json));
  Check(!ParseJson("{\"a\":9223372036854775808}", &json));
  Check(!ParseJson("{\"a\":1.0}", &json));
  Check(!ParseJson("{} trailing", &json));
  Check(!ParseJson(std::string(65537, ' '), &json));
  Check(!ParseJson("[" + std::string(30, '[') + "0" + std::string(30, ']') + "]", &json));
  Check(!ParseJson(R"({"a":"\u0000"})", &json));
  ConnectRequest request{"0123456789abcdef0123456789abcdef", "systemProxy",
                         Configuration(false), 10808};
  Check(ValidateConnectRequest(request));
  request.mode = "tun";
  request.configuration = Configuration(true);
  Check(ValidateConnectRequest(request));
  request.configuration = Configuration(false);
  Check(!ValidateConnectRequest(request));
  request.mode = "systemProxy";
  request.configuration = Replace(Configuration(false), "127.0.0.1", "0.0.0.0");
  Check(!ValidateConnectRequest(request));
  request.configuration = Replace(Configuration(false), "\"vless\"", "\"freedom\"");
  Check(!ValidateConnectRequest(request));
  request.configuration = Replace(Configuration(false), "\"loglevel\":\"none\"", "\"loglevel\":\"debug\"");
  Check(!ValidateConnectRequest(request));
  request.configuration = Replace(Configuration(false), "\"settings\":{}", "\"settings\":{},\"sniffing\":{}");
  Check(!ValidateConnectRequest(request));
  request.configuration = Replace(Configuration(false), "\"streamSettings\":", "\"mux\":{},\"streamSettings\":");
  Check(!ValidateConnectRequest(request));
  request.configuration = Replace(Configuration(false), "\"password\":", "\"privateKey\":");
  Check(!ValidateConnectRequest(request));
  request.configuration = Replace(Configuration(false), "\"outboundTag\":\"freely-proxy\"", "\"outboundTag\":\"missing\"");
  Check(!ValidateConnectRequest(request));
  request.configuration = Replace(Configuration(false), "\"tag\":\"freely-block\"", "\"tag\":\"freely-proxy\"");
  Check(!ValidateConnectRequest(request));
  request.configuration = Configuration(false);
  request.proxy_port = 80;
  Check(!ValidateConnectRequest(request));
  request.proxy_port = 10808;
  request.session_id = "../config";
  Check(!ValidateConnectRequest(request));
  request.session_id = "0123456789abcdef0123456789abcdef";
  request.mode = "shell";
  Check(!ValidateConnectRequest(request));
  ProxySnapshot original;
  original.flags = 9;
  original.pac_present = true;
  original.pac = L"https://example.test/config.pac";
  const auto owned = OwnedProxySnapshot(10808);
  Check(owned.flags == 2 && owned.proxy_present && !owned.pac_present);
  Check(owned.proxy == L"http=127.0.0.1:10808;https=127.0.0.1:10808");
  Check(DecideProxyRestore(original, owned, original) == RestoreDecision::already_restored);
  Check(DecideProxyRestore(original, owned, owned) == RestoreDecision::restore_owned);
  auto drift = owned;
  drift.bypass_present = true;
  drift.bypass = L"<local>";
  Check(DecideProxyRestore(original, owned, drift) == RestoreDecision::external_drift);
  auto empty = original;
  empty.proxy_present = true;
  Check(DecideProxyRestore(original, owned, empty) == RestoreDecision::external_drift);
  WindowsProxySnapshot baseline;
  baseline.settings = original;
  for (const auto* name : {L"ProxyEnable", L"ProxyServer", L"ProxyOverride",
                           L"AutoConfigURL", L"AutoDetect"}) {
    ProxyRegistryValue value;
    value.name = name;
    baseline.registry.push_back(value);
  }
  const auto intent = ProxyWriteIntent(baseline, 10808);
  Check(ProxyIntentMatches(baseline, intent, baseline));
  Check(ProxyIntentMatches(baseline, intent, intent));
  auto partial = baseline;
  partial.settings.proxy = intent.settings.proxy;
  partial.settings.proxy_present = true;
  partial.registry[1] = intent.registry[1];
  Check(ProxyIntentMatches(baseline, intent, partial));
  auto changed_pac = partial;
  changed_pac.settings.pac = L"https://foreign.test/config.pac";
  Check(!ProxyIntentMatches(baseline, intent, changed_pac));
  auto changed_bypass = partial;
  changed_bypass.settings.bypass = L"*";
  Check(!ProxyIntentMatches(baseline, intent, changed_bypass));
  auto changed_flags = partial;
  changed_flags.settings.flags = 16;
  Check(!ProxyIntentMatches(baseline, intent, changed_flags));
  auto changed_type = intent;
  changed_type.registry[0].type = 1;
  Check(!ProxyIntentMatches(baseline, intent, changed_type));
  auto absent = intent;
  absent.registry[4] = baseline.registry[4];
  Check(ProxyIntentMatches(baseline, intent, absent));
  auto empty_pac = intent;
  empty_pac.registry[3].present = true;
  empty_pac.registry[3].type = 1;
  empty_pac.registry[3].bytes = {0, 0};
  Check(ProxyIntentMatches(baseline, intent, empty_pac));
  auto name_change = intent;
  name_change.registry[0].name = L"ArbitraryRegistryValue";
  Check(!ProxyIntentMatches(baseline, intent, name_change));
  Check(std::wstring(kClientOwnershipMutexName) == L"Global\\FreelyClientSession");
  auto restoring = intent;
  restoring.settings = baseline.settings;
  Check(ProxyRestoreIntentMatches(baseline, intent, restoring));
  for (size_t crash_point = 0; crash_point < baseline.registry.size(); ++crash_point) {
    restoring.registry[crash_point] = baseline.registry[crash_point];
    Check(ProxyRestoreIntentMatches(baseline, intent, restoring));
  }
  Check(restoring == baseline);
  auto api_normalized = intent;
  api_normalized.settings = baseline.settings;
  api_normalized.registry[0].bytes = {0, 0, 0, 0};
  api_normalized.registry[1].bytes = {0, 0};
  api_normalized.registry[3].present = true;
  api_normalized.registry[3].type = 1;
  api_normalized.registry[3].bytes.clear();
  for (const auto character : baseline.settings.pac) {
    api_normalized.registry[3].bytes.push_back(static_cast<uint8_t>(character));
    api_normalized.registry[3].bytes.push_back(static_cast<uint8_t>(static_cast<uint32_t>(character) >> 8));
  }
  api_normalized.registry[3].bytes.push_back(0);
  api_normalized.registry[3].bytes.push_back(0);
  api_normalized.registry[4].bytes = {1, 0, 0, 0};
  Check(ProxyRestoreIntentMatches(baseline, intent, api_normalized));
  for (size_t crash_point = 0; crash_point < baseline.registry.size(); ++crash_point) {
    api_normalized.registry[crash_point] = baseline.registry[crash_point];
    Check(ProxyRestoreIntentMatches(baseline, intent, api_normalized));
  }
  auto restore_drift = restoring;
  restore_drift.registry[0] = intent.registry[0];
  restore_drift.registry[0].type = 1;
  Check(!ProxyRestoreIntentMatches(baseline, intent, restore_drift));
  restore_drift = restoring;
  restore_drift.registry[1] = intent.registry[1];
  restore_drift.registry[1].bytes = {42, 0, 0, 0};
  Check(!ProxyRestoreIntentMatches(baseline, intent, restore_drift));
  restore_drift = restoring;
  restore_drift.settings.pac_present = false;
  Check(!ProxyRestoreIntentMatches(baseline, intent, restore_drift));
  auto typed_baseline = baseline;
  typed_baseline.registry[0].present = true;
  typed_baseline.registry[0].type = 3;
  typed_baseline.registry[0].bytes = {7, 8};
  typed_baseline.registry[1].present = true;
  typed_baseline.registry[1].type = 2;
  typed_baseline.registry[1].bytes = {37, 0, 88, 0, 37, 0, 0, 0};
  typed_baseline.registry[2].present = true;
  typed_baseline.registry[2].type = 1;
  typed_baseline.registry[2].bytes = {0, 0};
  const auto typed_owned = ProxyWriteIntent(typed_baseline, 10808);
  auto typed_partial = typed_owned;
  typed_partial.settings = typed_baseline.settings;
  Check(ProxyRestoreIntentMatches(typed_baseline, typed_owned, typed_partial));
  for (size_t crash_point = 0; crash_point < typed_baseline.registry.size(); ++crash_point) {
    typed_partial.registry[crash_point] = typed_baseline.registry[crash_point];
    Check(ProxyRestoreIntentMatches(typed_baseline, typed_owned, typed_partial));
  }
  Check(typed_partial == typed_baseline);
  typed_partial.registry[0].type = 7;
  Check(!ProxyRestoreIntentMatches(typed_baseline, typed_owned, typed_partial));
  Check(ProxyJournalTransition("prepared", "prepared"));
  Check(ProxyJournalTransition("prepared", "configValidated"));
  Check(!ProxyJournalTransition("prepared", "modeApplied"));
  Check(ProxyJournalTransition("runtimeStarted", "proxyWriteIntent"));
  Check(ProxyJournalTransition("proxyWriteIntent", "teardownStarted"));
  Check(ProxyJournalTransition("teardownStarted", "baselineRestored"));
  Check(!ProxyJournalTransition("baselineRestored", "runtimeStarted"));
  Check(!ProxyJournalTransition("unknown", "teardownStarted"));
  std::cout << assertions << " native contract assertions passed\n";
  return 0;
}
