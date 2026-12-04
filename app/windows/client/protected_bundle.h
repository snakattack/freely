#ifndef FREELY_PROTECTED_BUNDLE_H
#define FREELY_PROTECTED_BUNDLE_H

#include <windows.h>

#include <string>
#include <vector>

namespace freely::client {

class ProtectedBundle {
 public:
  ~ProtectedBundle();
  bool Open(const std::wstring& module_name);
  bool MatchesProcess(HANDLE process, const std::wstring& file_name) const;
  const std::wstring& root() const { return root_; }

 private:
  bool Lock(const std::wstring& path, bool directory, bool enforce_acl = true);
  bool LockLibraries(const std::wstring& directory);
  std::wstring root_;
  std::vector<HANDLE> handles_;
};

}

#endif
