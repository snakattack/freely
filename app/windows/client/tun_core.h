#ifndef FREELY_TUN_CORE_H
#define FREELY_TUN_CORE_H

#include <winsock2.h>
#include <windows.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>

#include <functional>
#include <string>
#include <vector>

#include "client_contract.h"

namespace freely::client {

struct TunProcessIdentity {
  DWORD process_id = 0;
  FILETIME creation_time{};
};

class TunCore {
 public:
  TunCore();
  ~TunCore();
  TunCore(const TunCore&) = delete;
  TunCore& operator=(const TunCore&) = delete;

  bool Prepare(const ConnectRequest& request, const std::wstring& artifact_directory,
               const std::wstring& session_directory);
  bool Validate(const std::function<bool()>& cancelled, uint64_t deadline,
                const std::function<bool(const TunProcessIdentity&)>& before_resume);
  bool Start(const std::function<bool(const TunProcessIdentity&)>& before_resume);
  bool Alive() const;
  bool VerifyProxyTraffic(uint16_t port) const;
  bool Stop();
  const std::string& error() const;

 private:
  bool Launch(bool test, PROCESS_INFORMATION* process);
  bool FeedConfiguration();
  bool VerifyArtifact(const std::wstring& path, const std::string& expected_hash);
  bool LockDirectoryTree(const std::wstring& path);

  HANDLE job_ = nullptr;
  HANDLE process_ = nullptr;
  HANDLE input_writer_ = nullptr;
  std::vector<HANDLE> locked_handles_;
  std::wstring executable_;
  std::wstring session_directory_;
  std::wstring artifact_directory_;
  std::string configuration_;
  std::string error_ = "runtimeStartup";
};

}

#endif
