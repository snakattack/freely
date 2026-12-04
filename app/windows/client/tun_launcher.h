#ifndef FREELY_TUN_LAUNCHER_H
#define FREELY_TUN_LAUNCHER_H

#include <windows.h>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

#include "client_contract.h"

namespace freely::client {

class TunLauncher {
 public:
  TunLauncher();
  ~TunLauncher();
  TunLauncher(const TunLauncher&) = delete;
  TunLauncher& operator=(const TunLauncher&) = delete;

  SafeNativeReply Recover();
  SafeNativeReply Connect(const ConnectRequest& request,
                          const std::atomic_bool& cancelled);
  SafeNativeReply Status();
  SafeNativeReply Disconnect();
  void Cancel();

 private:
  bool EnsureStarted(bool observe_cancel);
  SafeNativeReply Exchange(const std::string& operation,
                           const ConnectRequest* request);
  void Close();

  std::timed_mutex startup_mutex_;
  HANDLE process_ = nullptr;
  DWORD process_id_ = 0;
  uint64_t process_created_ = 0;
  std::wstring pipe_name_;
  std::wstring helper_path_;
  std::vector<HANDLE> trusted_handles_;
  std::atomic_bool cancelled_{false};
  std::atomic_uint64_t generation_{1};
};

}

#endif
