#ifndef FREELY_TUN_RUNTIME_H
#define FREELY_TUN_RUNTIME_H

#include <winsock2.h>
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include "client_contract.h"
#include "tun_journal.h"

namespace freely::client {

class TunCore;

class TunRuntime {
 public:
  TunRuntime(std::wstring initiating_sid, std::wstring package_directory,
             std::wstring recovery_directory, std::function<HANDLE()> ownership_factory);
  ~TunRuntime();
  TunRuntime(const TunRuntime&) = delete;
  TunRuntime& operator=(const TunRuntime&) = delete;
  SafeNativeReply Connect(const ConnectRequest& request, uint64_t generation, uint64_t deadline_tick_ms,
                          const std::function<bool()>& cancelled);
  SafeNativeReply Disconnect(uint64_t generation = 0);
  void Monitor();
  SafeNativeReply Recover();
  SafeNativeReply Status();

 private:
  bool Teardown();
  bool AcquireOwnership();
  void ReleaseOwnership();
  SafeNativeReply Reject(const std::string& error);
  SafeNativeReply Fail(const std::string& error);
  std::wstring initiating_sid_;
  std::wstring package_directory_;
  std::wstring recovery_directory_;
  std::wstring journal_path_;
  std::function<HANDLE()> ownership_factory_;
  HANDLE ownership_ = nullptr;
  bool lock_owned_ = false;
  bool recovery_unknown_ = false;
  std::thread ownership_thread_;
  HANDLE ownership_release_ = nullptr;
  std::mutex operation_mutex_;
  std::mutex state_mutex_;
  SafeNativeReply state_;
  TunJournalRecord journal_;
  uint64_t generation_ = 0;
  uint64_t last_probe_ = 0;
  uint16_t proxy_port_ = 0;
  std::unique_ptr<TunCore> core_;
  HMODULE wintun_ = nullptr;
  void* adapter_ = nullptr;
  std::vector<HANDLE> staging_locks_;
};

}

#endif
