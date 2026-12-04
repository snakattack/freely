#ifndef FREELY_OWNED_CORE_H
#define FREELY_OWNED_CORE_H

#include <winsock2.h>
#include <windows.h>

#include <functional>
#include <string>
#include <vector>

#include "client_contract.h"

namespace freely::client {

struct CoreProcessIdentity {
  DWORD process_id = 0;
  FILETIME creation_time{};
};

class OwnedCore {
 public:
  OwnedCore();
  ~OwnedCore();
  OwnedCore(const OwnedCore&) = delete;
  OwnedCore& operator=(const OwnedCore&) = delete;

  bool Prepare(const ConnectRequest& request, const std::wstring& artifact_directory,
               const std::wstring& session_directory);
  bool Validate();
  bool Start(const std::function<bool(const CoreProcessIdentity&)>& before_resume);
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
