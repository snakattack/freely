#include "client_channel.h"

#include <flutter/standard_method_codec.h>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <variant>

#include "client_contract.h"
#include "proxy_guardian.h"
#include "tun_launcher.h"

namespace freely::client {
namespace {

using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;

const Value* Field(const Map& map, const char* key) {
  const auto entry = map.find(Value(key));
  return entry == map.end() ? nullptr : &entry->second;
}

bool StringField(const Map& map, const char* key, std::string* output) {
  const auto* value = Field(map, key);
  if (value == nullptr) return false;
  const auto* string = std::get_if<std::string>(value);
  if (string == nullptr) return false;
  *output = *string;
  return true;
}

bool Request(const Value* value, ConnectRequest* request) {
  if (value == nullptr) return false;
  const auto* map = std::get_if<Map>(value);
  if (map == nullptr || map->size() != 4 ||
      !StringField(*map, "sessionId", &request->session_id) ||
      !StringField(*map, "mode", &request->mode) ||
      !StringField(*map, "configuration", &request->configuration)) return false;
  const auto* port = Field(*map, "proxyPort");
  if (port == nullptr) return false;
  if (const auto* integer = std::get_if<int32_t>(port)) {
    request->proxy_port = *integer;
  } else if (const auto* wide_integer = std::get_if<int64_t>(port)) {
    if (*wide_integer < 1024 || *wide_integer > 65535) return false;
    request->proxy_port = static_cast<int32_t>(*wide_integer);
  } else {
    return false;
  }
  return ValidateConnectRequest(*request);
}

Value Reply(const SafeNativeReply& value) {
  Map reply{
      {Value("state"), Value(value.state)},
      {Value("runtimeAlive"), Value(value.runtime_alive)},
      {Value("integrationReady"), Value(value.integration_ready)},
      {Value("trafficVerified"), Value(value.traffic_verified)},
      {Value("cleanupVerified"), Value(value.cleanup_verified)},
      {Value("recoveryRequired"), Value(value.recovery_required)},
  };
  if (!value.error.empty()) reply.emplace(Value("error"), Value(value.error));
  if (!value.session_id.empty()) reply.emplace(Value("sessionId"), Value(value.session_id));
  if (!value.mode.empty()) reply.emplace(Value("mode"), Value(value.mode));
  return Value(reply);
}

SafeNativeReply Failure(const std::string& error, bool recovery = false) {
  SafeNativeReply reply;
  reply.state = "failed";
  reply.error = error;
  reply.cleanup_verified = !recovery;
  reply.recovery_required = recovery;
  return reply;
}

constexpr UINT kCompletionMessage = WM_APP + 177;

}

class ClientChannel::Implementation {
 public:
  explicit Implementation(HWND window) : window_(window), worker_([this]() { Run(); }) {}

  ~Implementation() {
    cancelled_ = true;
    proxy_.Cancel();
    tun_.Cancel();
    {
      std::lock_guard<std::mutex> lock(mutex_);
      stopping_ = true;
    }
    wake_.notify_one();
    worker_.join();
  }

  void Submit(std::string method, ConnectRequest request,
              std::unique_ptr<flutter::MethodResult<Value>> result) {
    if (method == "disconnect") {
      cancelled_ = true;
      proxy_.Cancel();
      tun_.Cancel();
    }
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (method == "connect") {
        if (connecting_) {
          result->Success(Reply(Failure("busy")));
          return;
        }
        connecting_ = true;
        cancelled_ = false;
      }
      requests_.push_back({std::move(method), std::move(request), std::move(result)});
    }
    wake_.notify_one();
  }

  void Complete() {
    std::deque<Completion> replies;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      replies.swap(replies_);
    }
    for (auto& reply : replies) reply.result->Success(Reply(reply.reply));
  }

 private:
  struct Task {
    std::string method;
    ConnectRequest request;
    std::unique_ptr<flutter::MethodResult<Value>> result;
  };

  struct Completion {
    std::unique_ptr<flutter::MethodResult<Value>> result;
    SafeNativeReply reply;
  };

  SafeNativeReply Execute(const Task& task) {
    if (task.method == "connect") {
      if (!recovery_checked_ || recovery_required_) return Failure("previousSession", true);
      if (!active_mode_.empty()) return Failure("busy");
      auto reply = task.request.mode == "tun"
          ? tun_.Connect(task.request, cancelled_)
          : proxy_.Connect(task.request, cancelled_);
      if (reply.state == "connected") active_mode_ = task.request.mode;
      recovery_required_ = reply.recovery_required;
      return reply;
    }
    if (task.method == "recover") {
      if (!active_mode_.empty()) return Failure("busy");
      const auto proxy = proxy_.Recover();
      const auto tun = tun_.Recover();
      recovery_required_ = proxy.recovery_required || tun.recovery_required ||
                           !proxy.cleanup_verified || !tun.cleanup_verified;
      recovery_checked_ = !recovery_required_;
      if (!proxy.cleanup_verified || proxy.recovery_required) return proxy;
      return tun;
    }
    if (task.method == "disconnect") {
      const auto proxy = proxy_.Disconnect();
      const auto tun = tun_.Disconnect();
      const bool clean = proxy.cleanup_verified && tun.cleanup_verified &&
                         !proxy.recovery_required && !tun.recovery_required;
      recovery_required_ = !clean;
      if (clean) active_mode_.clear();
      if (!proxy.cleanup_verified || proxy.recovery_required) return proxy;
      return tun;
    }
    if (!recovery_checked_ || recovery_required_) return Failure("previousSession", true);
    if (active_mode_.empty()) return SafeNativeReply{};
    auto reply = active_mode_ == "tun" ? tun_.Status() : proxy_.Status();
    if (reply.state != "connected") {
      recovery_required_ = reply.recovery_required || !reply.cleanup_verified;
      if (!recovery_required_) active_mode_.clear();
    }
    return reply;
  }

  void Run() {
    for (;;) {
      Task task;
      {
        std::unique_lock<std::mutex> lock(mutex_);
        wake_.wait(lock, [this]() { return stopping_ || !requests_.empty(); });
        if (stopping_) break;
        task = std::move(requests_.front());
        requests_.pop_front();
      }
      auto reply = Execute(task);
      SecureZeroMemory(task.request.configuration.data(), task.request.configuration.size());
      {
        std::lock_guard<std::mutex> lock(mutex_);
        if (task.method == "connect") connecting_ = false;
        replies_.push_back({std::move(task.result), std::move(reply)});
      }
      PostMessageW(window_, kCompletionMessage, 0, 0);
    }
  }

  HWND window_;
  ProxyGuardian proxy_;
  TunLauncher tun_;
  std::atomic_bool cancelled_{false};
  std::mutex mutex_;
  std::condition_variable wake_;
  std::deque<Task> requests_;
  std::deque<Completion> replies_;
  bool stopping_ = false;
  bool connecting_ = false;
  bool recovery_required_ = false;
  bool recovery_checked_ = false;
  std::string active_mode_;
  std::thread worker_;
};

ClientChannel::ClientChannel(flutter::BinaryMessenger* messenger, HWND window)
    : implementation_(std::make_unique<Implementation>(window)),
      channel_(std::make_unique<flutter::MethodChannel<Value>>(
          messenger, "freely/client_xray",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& method = call.method_name();
    ConnectRequest request;
    if (method == "connect") {
      if (!Request(call.arguments(), &request)) {
        result->Success(Reply(Failure("configValidation")));
        return;
      }
    } else if (method == "recover" || method == "status" || method == "disconnect") {
      if (call.arguments() != nullptr &&
          !std::holds_alternative<std::monostate>(*call.arguments())) {
        result->Success(Reply(Failure("configValidation")));
        return;
      }
    } else {
      result->NotImplemented();
      return;
    }
    implementation_->Submit(method, std::move(request), std::move(result));
  });
}

ClientChannel::~ClientChannel() {
  channel_->SetMethodCallHandler(nullptr);
  implementation_.reset();
}

bool ClientChannel::HandleMessage(UINT message) {
  if (message != kCompletionMessage) return false;
  implementation_->Complete();
  return true;
}

}
