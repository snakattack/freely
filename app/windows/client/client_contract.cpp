#include "client_contract.h"

#include <algorithm>
#include <initializer_list>
#include <limits>
#include <set>
#include <utility>

namespace freely::client {
namespace {

class JsonReader {
 public:
  explicit JsonReader(const std::string& input) : input_(input) {}

  bool Parse(JsonValue* value) {
    if (input_.empty() || input_.size() > 65536 || value == nullptr) return false;
    if (!ReadValue(value, 0)) return false;
    Space();
    return position_ == input_.size();
  }

 private:
  void Space() {
    while (position_ < input_.size() &&
           (input_[position_] == ' ' || input_[position_] == '\r' ||
            input_[position_] == '\n' || input_[position_] == '\t')) {
      ++position_;
    }
  }

  bool Take(char expected) {
    Space();
    if (position_ >= input_.size() || input_[position_] != expected) return false;
    ++position_;
    return true;
  }

  bool ReadString(std::string* output) {
    if (!Take('"')) return false;
    output->clear();
    while (position_ < input_.size()) {
      auto value = static_cast<unsigned char>(input_[position_++]);
      if (value == '"') return true;
      if (value < 0x20 || value > 0x7e || output->size() >= 2048) return false;
      if (value == '\\') {
        if (position_ >= input_.size()) return false;
        const char escape = input_[position_++];
        switch (escape) {
          case '"': value = '"'; break;
          case '\\': value = '\\'; break;
          case '/': value = '/'; break;
          case 'u': {
            if (position_ + 4 > input_.size()) return false;
            unsigned code = 0;
            for (size_t index = 0; index < 4; ++index) {
              const char digit = input_[position_++];
              unsigned nibble;
              if (digit >= '0' && digit <= '9') nibble = digit - '0';
              else if (digit >= 'a' && digit <= 'f') nibble = digit - 'a' + 10;
              else if (digit >= 'A' && digit <= 'F') nibble = digit - 'A' + 10;
              else return false;
              code = (code << 4) | nibble;
            }
            if (code < 0x20 || code > 0x7e) return false;
            value = static_cast<unsigned char>(code);
            break;
          }
          default: return false;
        }
      }
      output->push_back(static_cast<char>(value));
    }
    return false;
  }

  bool ReadInteger(JsonValue* value) {
    Space();
    const size_t start = position_;
    bool negative = false;
    if (position_ < input_.size() && input_[position_] == '-') {
      negative = true;
      ++position_;
    }
    if (position_ >= input_.size() || input_[position_] < '0' ||
        input_[position_] > '9') return false;
    uint64_t number = 0;
    const size_t digits_start = position_;
    while (position_ < input_.size() && input_[position_] >= '0' &&
           input_[position_] <= '9') {
      if (position_ > digits_start && input_[digits_start] == '0') return false;
      const auto digit = static_cast<uint64_t>(input_[position_] - '0');
      if (number > (static_cast<uint64_t>(std::numeric_limits<int64_t>::max()) -
                    digit) / 10) return false;
      number = number * 10 + digit;
      ++position_;
    }
    if (position_ == start) return false;
    value->kind = JsonKind::integer;
    value->integer = negative ? -static_cast<int64_t>(number)
                              : static_cast<int64_t>(number);
    return true;
  }

  bool Literal(const char* literal, size_t length) {
    if (input_.compare(position_, length, literal) != 0) return false;
    position_ += length;
    return true;
  }

  bool ReadValue(JsonValue* value, size_t depth) {
    if (depth > 16 || ++nodes_ > 512) return false;
    Space();
    if (position_ >= input_.size()) return false;
    const char first = input_[position_];
    if (first == '"') {
      value->kind = JsonKind::string;
      return ReadString(&value->string);
    }
    if (first == '{') {
      value->kind = JsonKind::object;
      ++position_;
      if (Take('}')) return true;
      do {
        std::string key;
        JsonValue child;
        if (!ReadString(&key) || !Take(':') || !ReadValue(&child, depth + 1) ||
            !value->object.emplace(key, std::move(child)).second) return false;
        if (Take('}')) return true;
      } while (Take(','));
      return false;
    }
    if (first == '[') {
      value->kind = JsonKind::array;
      ++position_;
      if (Take(']')) return true;
      do {
        JsonValue child;
        if (!ReadValue(&child, depth + 1)) return false;
        value->array.push_back(std::move(child));
        if (Take(']')) return true;
      } while (Take(','));
      return false;
    }
    if (first == 't' || first == 'f') {
      value->kind = JsonKind::boolean;
      value->boolean = first == 't';
      return first == 't' ? Literal("true", 4) : Literal("false", 5);
    }
    if (first == 'n') return Literal("null", 4);
    return ReadInteger(value);
  }

  const std::string& input_;
  size_t position_ = 0;
  size_t nodes_ = 0;
};

bool Keys(const JsonValue& value, std::initializer_list<const char*> required,
          std::initializer_list<const char*> optional = {}) {
  if (value.kind != JsonKind::object) return false;
  std::set<std::string> allowed;
  for (const auto* key : required) {
    if (value.Get(key) == nullptr) return false;
    allowed.insert(key);
  }
  for (const auto* key : optional) allowed.insert(key);
  for (const auto& entry : value.object) {
    if (allowed.count(entry.first) == 0) return false;
  }
  return true;
}

bool Text(const JsonValue* value, const std::string& expected) {
  return value != nullptr && value->kind == JsonKind::string &&
         value->string == expected;
}

bool Number(const JsonValue* value, int64_t expected) {
  return value != nullptr && value->kind == JsonKind::integer &&
         value->integer == expected;
}

bool SafeAddress(const JsonValue* value) {
  if (value == nullptr || value->kind != JsonKind::string ||
      value->string.empty() || value->string.size() > 253) return false;
  return std::all_of(value->string.begin(), value->string.end(), [](char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '-' || c == '.' || c == ':';
  });
}

bool Hex(const JsonValue* value, size_t minimum, size_t maximum) {
  if (value == nullptr || value->kind != JsonKind::string ||
      value->string.size() < minimum || value->string.size() > maximum ||
      value->string.size() % 2 != 0) return false;
  return std::all_of(value->string.begin(), value->string.end(), [](char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
  });
}

bool Uuid(const JsonValue* value) {
  if (value == nullptr || value->kind != JsonKind::string ||
      value->string.size() != 36) return false;
  for (size_t index = 0; index < 36; ++index) {
    const char c = value->string[index];
    if (index == 8 || index == 13 || index == 18 || index == 23) {
      if (c != '-') return false;
    } else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
                 (c >= 'A' && c <= 'F'))) return false;
  }
  return true;
}

bool PublicKey(const JsonValue* value) {
  if (value == nullptr || value->kind != JsonKind::string ||
      value->string.size() != 43) return false;
  return std::all_of(value->string.begin(), value->string.end(), [](char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '-' || c == '_';
  });
}

bool SelectedOutbound(const JsonValue& outbound) {
  if (!Keys(outbound, {"tag", "protocol", "settings", "streamSettings"}) ||
      !Text(outbound.Get("tag"), "freely-proxy") ||
      !Text(outbound.Get("protocol"), "vless")) return false;
  const auto& settings = *outbound.Get("settings");
  if (!Keys(settings, {"vnext"})) return false;
  const auto* next = settings.Get("vnext");
  if (next->kind != JsonKind::array || next->array.size() != 1) return false;
  const auto& endpoint = next->array.front();
  if (!Keys(endpoint, {"address", "port", "users"}) ||
      !SafeAddress(endpoint.Get("address"))) return false;
  const auto* port = endpoint.Get("port");
  if (port->kind != JsonKind::integer || port->integer < 1 ||
      port->integer > 65535) return false;
  const auto* users = endpoint.Get("users");
  if (users->kind != JsonKind::array || users->array.size() != 1) return false;
  const auto& user = users->array.front();
  if (!Keys(user, {"id", "encryption", "flow"}) || !Uuid(user.Get("id")) ||
      !Text(user.Get("encryption"), "none") ||
      !Text(user.Get("flow"), "xtls-rprx-vision")) return false;
  const auto& stream = *outbound.Get("streamSettings");
  if (!Keys(stream, {"network", "security", "realitySettings"}) ||
      !Text(stream.Get("network"), "tcp") ||
      !Text(stream.Get("security"), "reality")) return false;
  const auto& reality = *stream.Get("realitySettings");
  if (!Keys(reality, {"serverName", "fingerprint", "password", "shortId"}) ||
      !SafeAddress(reality.Get("serverName")) ||
      !PublicKey(reality.Get("password")) ||
      !Hex(reality.Get("shortId"), 0, 16)) return false;
  const auto* fingerprint = reality.Get("fingerprint");
  if (fingerprint->kind != JsonKind::string) return false;
  return fingerprint->string == "chrome";
}

bool Configuration(const ConnectRequest& request, const JsonValue& config) {
  if (!Keys(config, {"log", "inbounds", "outbounds", "routing"})) return false;
  const auto& log = *config.Get("log");
  if (!Keys(log, {"loglevel", "access", "error"}) ||
      !Text(log.Get("loglevel"), "none") ||
      !Text(log.Get("access"), "none") ||
      !Text(log.Get("error"), "none")) return false;
  const auto* outbounds = config.Get("outbounds");
  if (outbounds->kind != JsonKind::array || outbounds->array.size() != 2 ||
      !SelectedOutbound(outbounds->array[0])) return false;
  const auto& blocked = outbounds->array[1];
  if (!Keys(blocked, {"tag", "protocol", "settings"}) ||
      !Text(blocked.Get("tag"), "freely-block") ||
      !Text(blocked.Get("protocol"), "blackhole") ||
      !Keys(*blocked.Get("settings"), {})) return false;
  const auto* inbounds = config.Get("inbounds");
  const bool tun = request.mode == "tun";
  if (inbounds->kind != JsonKind::array ||
      inbounds->array.size() != (tun ? 2U : 1U)) return false;
  const auto& http = inbounds->array[0];
  if (!Keys(http, {"tag", "protocol", "listen", "port", "settings"}) ||
      !Text(http.Get("tag"), "freely-http") ||
      !Text(http.Get("protocol"), "http") ||
      !Text(http.Get("listen"), "127.0.0.1") ||
      !Number(http.Get("port"), request.proxy_port) ||
      !Keys(*http.Get("settings"), {})) return false;
  if (tun) {
    const auto& inbound = inbounds->array[1];
    if (!Keys(inbound, {"tag", "protocol", "port", "settings"}) ||
        !Text(inbound.Get("tag"), "freely-tun") ||
        !Text(inbound.Get("protocol"), "tun") ||
        !Number(inbound.Get("port"), 0)) return false;
    const auto& settings = *inbound.Get("settings");
    if (!Keys(settings, {"name", "MTU", "userLevel"}) ||
        !Text(settings.Get("name"), "freely-" + request.session_id) ||
        !Number(settings.Get("MTU"), 1500) ||
        !Number(settings.Get("userLevel"), 0)) return false;
  }
  const auto& routing = *config.Get("routing");
  if (!Keys(routing, {"domainStrategy", "rules"}) ||
      !Text(routing.Get("domainStrategy"), "AsIs")) return false;
  const auto* rules = routing.Get("rules");
  if (rules->kind != JsonKind::array || rules->array.size() != 1) return false;
  const auto& rule = rules->array[0];
  if (!Keys(rule, {"type", "inboundTag", "outboundTag"}) ||
      !Text(rule.Get("type"), "field") ||
      !Text(rule.Get("outboundTag"), "freely-proxy")) return false;
  const auto* tags = rule.Get("inboundTag");
  if (tags->kind != JsonKind::array || tags->array.size() != (tun ? 2U : 1U) ||
      !Text(&tags->array[0], "freely-http")) return false;
  return !tun || Text(&tags->array[1], "freely-tun");
}

}

const JsonValue* JsonValue::Get(const std::string& key) const {
  if (kind != JsonKind::object) return nullptr;
  const auto found = object.find(key);
  return found == object.end() ? nullptr : &found->second;
}

bool ParseJson(const std::string& input, JsonValue* result) {
  JsonValue parsed;
  if (!JsonReader(input).Parse(&parsed)) return false;
  if (result == nullptr) return false;
  *result = std::move(parsed);
  return true;
}

bool IsSessionId(const std::string& input) {
  return input.size() == 32 &&
         std::all_of(input.begin(), input.end(), [](char c) {
           return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
         });
}

bool ValidateConnectRequest(const ConnectRequest& request) {
  if (!IsSessionId(request.session_id) ||
      (request.mode != "tun" && request.mode != "systemProxy") ||
      request.proxy_port < 1024 || request.proxy_port > 65535) return false;
  JsonValue config;
  return ParseJson(request.configuration, &config) && Configuration(request, config);
}

bool ProxySnapshot::operator==(const ProxySnapshot& other) const {
  return flags == other.flags && proxy_present == other.proxy_present &&
         proxy == other.proxy && bypass_present == other.bypass_present &&
         bypass == other.bypass && pac_present == other.pac_present &&
         pac == other.pac;
}

bool ProxySnapshot::operator!=(const ProxySnapshot& other) const {
  return !(*this == other);
}

bool ProxyRegistryValue::operator==(const ProxyRegistryValue& other) const {
  return name == other.name && present == other.present && type == other.type &&
         bytes == other.bytes;
}

bool WindowsProxySnapshot::operator==(const WindowsProxySnapshot& other) const {
  return settings == other.settings && registry == other.registry;
}

WindowsProxySnapshot ProxyWriteIntent(const WindowsProxySnapshot& original,
                                      uint16_t port) {
  WindowsProxySnapshot intent;
  intent.settings = OwnedProxySnapshot(port);
  for (const auto& previous : original.registry) {
    ProxyRegistryValue value;
    value.name = previous.name;
    if (value.name == L"ProxyEnable" || value.name == L"AutoDetect") {
      value.present = true;
      value.type = 4;
      value.bytes = {static_cast<uint8_t>(value.name == L"ProxyEnable" ? 1 : 0), 0, 0, 0};
    } else if (value.name == L"ProxyServer") {
      value.present = true;
      value.type = 1;
      for (const auto character : intent.settings.proxy) {
        value.bytes.push_back(static_cast<uint8_t>(character));
        value.bytes.push_back(static_cast<uint8_t>(static_cast<uint32_t>(character) >> 8));
      }
      value.bytes.push_back(0);
      value.bytes.push_back(0);
    }
    intent.registry.push_back(std::move(value));
  }
  return intent;
}

bool ProxyIntentMatches(const WindowsProxySnapshot& original,
                        const WindowsProxySnapshot& intended,
                        const WindowsProxySnapshot& current) {
  const auto same_or_intended = [](const auto& first, const auto& target, const auto& actual) {
    return actual == first || actual == target;
  };
  const auto& initial = original.settings;
  const auto& target = intended.settings;
  const auto& actual = current.settings;
  if (!same_or_intended(initial.flags, target.flags, actual.flags) ||
      !same_or_intended(initial.proxy, target.proxy, actual.proxy) ||
      !same_or_intended(initial.bypass, target.bypass, actual.bypass) ||
      !same_or_intended(initial.pac, target.pac, actual.pac) ||
      original.registry.size() != 5 || intended.registry.size() != 5 ||
      current.registry.size() != 5) return false;
  for (size_t index = 0; index < 5; ++index) {
    const auto& first = original.registry[index];
    const auto& next = intended.registry[index];
    const auto& value = current.registry[index];
    if (value.name != first.name || value.name != next.name) return false;
    if (value == first || value == next) continue;
    if ((value.name == L"ProxyOverride" || value.name == L"AutoConfigURL") &&
        value.present && value.type == 1 && value.bytes == std::vector<uint8_t>{0, 0}) continue;
    if (value.name == L"AutoDetect" && !value.present && value.type == 0 && value.bytes.empty()) continue;
    return false;
  }
  return true;
}

bool ProxyRestoreIntentMatches(const WindowsProxySnapshot& original,
                               const WindowsProxySnapshot& owned,
                               const WindowsProxySnapshot& current) {
  if (original.registry.size() != 5 || owned.registry.size() != 5 ||
      current.registry.size() != 5) return false;
  const auto pair_matches = [](bool first_present, const std::wstring& first,
                               bool next_present, const std::wstring& next,
                               bool actual_present, const std::wstring& actual) {
    return (first_present == actual_present && first == actual) ||
           (next_present == actual_present && next == actual);
  };
  const auto& first = original.settings;
  const auto& next = owned.settings;
  const auto& actual = current.settings;
  if ((actual.flags != first.flags && actual.flags != next.flags) ||
      !pair_matches(first.proxy_present, first.proxy, next.proxy_present, next.proxy,
                    actual.proxy_present, actual.proxy) ||
      !pair_matches(first.bypass_present, first.bypass, next.bypass_present, next.bypass,
                    actual.bypass_present, actual.bypass) ||
      !pair_matches(first.pac_present, first.pac, next.pac_present, next.pac,
                    actual.pac_present, actual.pac)) return false;
  for (size_t index = 0; index < 5; ++index) {
    const auto& baseline = original.registry[index];
    const auto& applied = owned.registry[index];
    const auto& value = current.registry[index];
    if (value.name != baseline.name || value.name != applied.name) return false;
    if (value == baseline || value == applied) continue;
    ProxyRegistryValue api;
    api.name = baseline.name;
    api.present = true;
    if (api.name == L"ProxyEnable" || api.name == L"AutoDetect") {
      api.type = 4;
      api.bytes = {static_cast<uint8_t>((first.flags &
          (api.name == L"ProxyEnable" ? 2 : 8)) != 0), 0, 0, 0};
    } else if (api.name == L"ProxyServer" || api.name == L"ProxyOverride" ||
               api.name == L"AutoConfigURL") {
      api.type = 1;
      const auto& text = api.name == L"ProxyServer" ? first.proxy :
                         api.name == L"ProxyOverride" ? first.bypass : first.pac;
      for (const auto character : text) {
        api.bytes.push_back(static_cast<uint8_t>(character));
        api.bytes.push_back(static_cast<uint8_t>(static_cast<uint32_t>(character) >> 8));
      }
      api.bytes.push_back(0);
      api.bytes.push_back(0);
    } else return false;
    if (!(value == api)) return false;
  }
  return true;
}

bool ProxyJournalTransition(const std::string& current, const std::string& next) {
  const std::vector<std::string> phases{
      "prepared", "configValidated", "runtimeStarted", "proxyWriteIntent",
      "modeApplied", "readinessConfirmed", "teardownStarted", "baselineRestored"};
  const auto first = std::find(phases.begin(), phases.end(), current);
  const auto second = std::find(phases.begin(), phases.end(), next);
  if (first == phases.end() || second == phases.end()) return false;
  return first == second || second == first + 1 || next == "teardownStarted";
}

RestoreDecision DecideProxyRestore(const ProxySnapshot& original,
                                  const ProxySnapshot& owned,
                                  const ProxySnapshot& current) {
  if (current == original) return RestoreDecision::already_restored;
  if (current == owned) return RestoreDecision::restore_owned;
  return RestoreDecision::external_drift;
}

ProxySnapshot OwnedProxySnapshot(uint16_t port) {
  ProxySnapshot result;
  result.flags = 2;
  result.proxy_present = true;
  result.proxy = L"http=127.0.0.1:" + std::to_wstring(port) +
                 L";https=127.0.0.1:" + std::to_wstring(port);
  return result;
}

}
