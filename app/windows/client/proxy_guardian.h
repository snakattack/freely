#ifndef FREELY_PROXY_GUARDIAN_H
#define FREELY_PROXY_GUARDIAN_H

#include <windows.h>

#include <atomic>
#include <mutex>
#include <memory>
#include <string>

#include "client_contract.h"
#include "protected_bundle.h"

namespace freely::client {

class ProxyGuardian {
 public:
  ProxyGuardian();
  ~ProxyGuardian();
  ProxyGuardian(const ProxyGuardian&) = delete;
  ProxyGuardian& operator=(const ProxyGuardian&) = delete;

  SafeNativeReply Recover();
  SafeNativeReply Connect(const ConnectRequest& request,
                          const std::atomic_bool& cancelled);
  SafeNativeReply Status();
  SafeNativeReply Disconnect();
  void Cancel();

 private:
  bool EnsureStarted();
  SafeNativeReply Exchange(uint32_t operation, const ConnectRequest* request);
  void Close();

  std::unique_ptr<ProtectedBundle> bundle_;
  HANDLE pipe_ = INVALID_HANDLE_VALUE;
  HANDLE process_ = nullptr;
  std::atomic_bool cancelled_{false};
  std::mutex cancel_mutex_;
};

int RunProxyGuardian(const std::wstring& pipe_name, DWORD parent_pid,
                     uint64_t parent_created);

}

#endif
